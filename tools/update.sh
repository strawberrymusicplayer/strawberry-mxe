#!/bin/bash
#
#  STRAWBERRY MXE GITHUB ACTION UPDATE SCRIPT
#  Copyright (C) 2022-2026 Jonas Kvinge
#
#  This program is free software: you can redistribute it and/or modify
#  it under the terms of the GNU General Public License as published by
#  the Free Software Foundation, either version 3 of the License, or
#  (at your option) any later version.
#
#  This program is distributed in the hope that it will be useful,
#  but WITHOUT ANY WARRANTY; without even the implied warranty of
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#  GNU General Public License for more details.
#
#  You should have received a copy of the GNU General Public License
#  along with this program.  If not, see <http://www.gnu.org/licenses/>.
#

function timestamp() { date '+%Y-%m-%d %H:%M:%S'; }
function status() { echo "[$(timestamp)] $*"; }
function error() { echo "[$(timestamp)] ERROR: $*" >&2; }

function update_repo() {

  git fetch >/dev/null 2>&1 || exit 1
  if [ $? -ne 0 ]; then
    error "Could not fetch"
    exit 1
  fi

  git checkout . >/dev/null 2>&1
  if [ $? -ne 0 ]; then
    error "Could not checkout ."
    exit 1
  fi

  if ! [ "$(git branch | head -1 | cut -d ' ' -f2)" = "master" ]; then
    git checkout master >/dev/null 2>&1
    if [ $? -ne 0 ]; then
      error "Could not checkout master branch."
      exit 1
    fi
  fi

  git pull origin master --rebase >/dev/null 2>&1
  if [ $? -ne 0 ]; then
    error "Could not pull with rebase."
    exit 1
  fi

}

function merge_prs() {

  local prs
  local pr
  local pr_json
  local pr_author
  local pr_head
  local pr_base
  local pr_branch
  local pr_title
  local pr_update
  local pr_mergeable
  local pr_merge_state
  local package_shortname
  local package_version
  local review_decision
  local status_check_rollup
  local status_check_ok
  local status_check_total
  local status_check
  local status_check_name

  # gh pr list only returns 30 pull requests by default.
  prs=$(gh pr list --limit 1000 --json number | jq '.[].number')
  if [ "${prs}" = "" ]; then
    return
  fi

  for pr in ${prs}; do
    # Get everything in one request, so the checks below are for the same head commit that is merged.
    pr_json=$(gh pr view "${pr}" --json 'author,baseRefName,headRefName,headRefOid,isDraft,mergeable,mergeStateStatus,reviewDecision,statusCheckRollup,title')
    if [ $? -ne 0 ] || [ "${pr_json}" = "" ]; then
      error "Could not get pull request ${pr}."
      continue
    fi
    pr_head=$(echo "${pr_json}" | jq -r '.headRefOid')
    if [ "${pr_head}" = "" ] || [ "${pr_head}" = "null" ]; then
      status "Skipping pull request ${pr}: could not get head commit."
      continue
    fi
    pr_base=$(echo "${pr_json}" | jq -r '.baseRefName')
    if ! [ "${pr_base}" = "master" ]; then
      status "Skipping pull request ${pr}: base branch is ${pr_base}, not master."
      continue
    fi
    # Only merge dependency updates, from dependabot or created by update_package.
    pr_author=$(echo "${pr_json}" | jq -r '.author.login')
    pr_branch=$(echo "${pr_json}" | jq -r '.headRefName')
    pr_title=$(echo "${pr_json}" | jq -r '.title')
    pr_update=0
    # gh reports dependabot as app/dependabot.
    if [ "${pr_author}" = "app/dependabot" ]; then
      if [[ "${pr_branch}" == dependabot/* ]]; then
        pr_update=1
      fi
    elif [ "${pr_author}" = "${gh_username}" ] || [ "${pr_author}" = "jonaski" ]; then
      # update_package creates the branch <package>_<version with dots replaced by underscores> with the title "Update <package> to <version>".
      if [[ "${pr_title}" =~ ^Update\ ([^ ]+)\ to\ ([^ ]+)$ ]]; then
        package_shortname="${BASH_REMATCH[1]}"
        package_version="${BASH_REMATCH[2]}"
        if [ "${pr_branch}" = "${package_shortname}_${package_version//./_}" ] && { [ "${package_shortname}" = "qt6" ] || [ -f "src/${package_shortname}.mk" ]; }; then
          pr_update=1
        fi
      fi
    fi
    if ! [ "${pr_update}" = "1" ]; then
      status "Skipping pull request ${pr}: not a dependency update (author ${pr_author}, branch ${pr_branch})."
      continue
    fi
    if ! [ "$(echo "${pr_json}" | jq '.isDraft')" = "false" ]; then
      status "Skipping pull request ${pr}: draft."
      continue
    fi
    pr_mergeable=$(echo "${pr_json}" | jq -r '.mergeable')
    if ! [ "${pr_mergeable}" = "MERGEABLE" ]; then
      status "Skipping pull request ${pr}: mergeable is ${pr_mergeable}."
      continue
    fi
    pr_merge_state=$(echo "${pr_json}" | jq -r '.mergeStateStatus')
    if ! [ "${pr_merge_state}" = "CLEAN" ]; then
      status "Skipping pull request ${pr}: merge state is ${pr_merge_state}."
      continue
    fi
    review_decision=$(echo "${pr_json}" | jq -r '.reviewDecision')
    if [ ! "${review_decision}" = "" ] && [ ! "${review_decision}" = "APPROVED" ] ; then
      status "Skipping pull request ${pr}: review decision is ${review_decision}."
      continue
    fi
    status_check_rollup="${pr_json}"
    status_check_ok="1"
    status_check_total=$(echo "${status_check_rollup}" | jq '.statusCheckRollup | length')
    # A new pull request can be clean before the checks are registered, so don't merge without any checks.
    if [ "${status_check_total}" = "" ] || [ "${status_check_total}" = "0" ]; then
      status "Skipping pull request ${pr}: no status checks."
      continue
    fi
    for ((i = 0; i < status_check_total; i++)); do
      # Use the conclusion of completed check runs, legacy commit statuses have a state instead.
      status_check=$(echo "${status_check_rollup}" | jq -r ".statusCheckRollup[${i}] | if .__typename == \"StatusContext\" then .state elif .status == \"COMPLETED\" then .conclusion else .status end")
      if ! [ "${status_check}" = "SUCCESS" ] && ! [ "${status_check}" = "NEUTRAL" ] && ! [ "${status_check}" = "SKIPPED" ]; then
        status_check_ok=0
        status_check_name=$(echo "${status_check_rollup}" | jq -r ".statusCheckRollup[${i}] | .name // .context")
        break
      fi
    done
    if ! [ "${status_check_ok}" = "1" ]; then
      status "Skipping pull request ${pr}: status check ${status_check_name} is ${status_check}."
      continue
    fi
    status "Merging pull request ${pr}."
    gh pr merge -dr --match-head-commit "${pr_head}" "${pr}"
  done

}

function update_packages() {

  local package_files
  local package_file
  local package_name
  local failed=0

  make update
  #if [ $? -ne 0 ]; then
  #  echo "make update failed :("
  #  exit 1
  #fi

  package_files=$(git ls-files src/*.mk --modified || exit 1)
  if [ "${package_files}" = "" ]; then
    return
  fi

  for package_file in ${package_files}; do

    package_name=$(grep '^PKG\s*:= ' "${package_file}" | sed -e 's/^PKG\s*:= \(.*\)/\1/' || exit 1)
    if [ "${package_name}" = "" ]; then
      continue
    fi

    # Ignore qt6 packages except qt6-qtbase
    if [ ! "$(echo "${package_name}" | grep '^qt6-')" = "" ] && [ "$(echo "${package_name}" | grep '^qt6-qtbase$')" = "" ]; then
      continue
    fi

    # Ignore gstreamer plugins
    if [ ! "$(echo "${package_name}" | grep -e '^gst-plugins-' -e '^gst-libav$')" = "" ]; then
      continue
    fi

    update_package "${package_file}" || failed=1

    if ! [ "$(git branch | head -1 | cut -d ' ' -f2)" = "master" ]; then
      git checkout master >/dev/null 2>&1
      if [ $? -ne 0 ]; then
        error "Could not checkout master branch."
        return 1
      fi
    fi

  done

  # Fail after checking all packages, so a broken update doesn't go unnoticed.
  return ${failed}

}

function update_package() {

  local package_file
  local package_name
  local package_version
  local package_branch
  local package_shortname
  local package_files
  local pr_count
  local pr_mergeable
  local branch_head

  package_file="${1}"

  package_name=$(grep '^PKG\s*:= ' "${package_file}" | sed -e 's/^PKG\s*:= \(.*\)/\1/' || exit 1)
  if [ "${package_name}" = "" ]; then
    error "Could not get package name for ${package_file}"
    git checkout "${package_file}"
    return 1
  fi

  package_version=$(grep '$(PKG)_VERSION\s\+:=\s\+' "${package_file}" | sed -e 's/^\$(PKG)_VERSION\s\+:=\s\+\(.*\)/\1/' || exit 1)
  if [ "${package_version}" = "" ]; then
    error "Could not get package version for ${package_file}"
    git checkout "${package_file}"
    return 1
  fi

  # The version is used in git and gh commands, so don't allow anything else than a plain version or commit.
  if ! [[ "${package_version}" =~ ^[0-9A-Za-z][0-9A-Za-z._+-]*$ ]]; then
    error "Invalid version for ${package_name}: ${package_version}"
    git checkout "${package_file}"
    return 1
  fi

  # Make sure we have a checksum, otherwise the update failed.
  grep '^\$(PKG)_CHECKSUM\s\+:=\s\+$' "${package_file}" >/dev/null 2>&1
  if [ $? -eq 0 ]; then
    error "Skipping ${package_name} (${package_file}), invalid checksum."
    git checkout "${package_file}"
    return 1
  fi

  if [ "${package_name}" = "qt6-qtbase" ]; then
    package_shortname="qt6"
    package_files=$(git ls-files src/qt6-*.mk --modified | tr '\n' ' ')
  elif [ "${package_name}" = "gstreamer" ]; then
    package_shortname="${package_name}"
    package_files="${package_file} $(git ls-files src/gst-*.mk --modified | tr '\n' ' ')"
  else
    package_shortname="${package_name}"
    package_files="${package_file}"
  fi

  package_branch="${package_shortname}_$(echo ${package_version} | sed 's/\./_/g')"

  # Check all pull requests first, closed ones too, so an update that was closed on purpose isn't pushed or opened again.
  pr_count=$(gh pr list --repo "${repo}" --head "${package_branch}" --state all --json number --jq 'length')
  if [ $? -ne 0 ] || [ "${pr_count}" = "" ]; then
    error "Could not list pull requests for ${package_branch}."
    git checkout ${package_files}
    return 1
  fi

  if [ "${pr_count}" = "0" ]; then
    # Check the remote, the branch can exist without a pull request if creating the pull request failed in an earlier run.
    if ! git ls-remote --exit-code --heads origin "${package_branch}" >/dev/null 2>&1; then
      # A local branch that was never pushed can have commits that would be lost, so leave it alone.
      if git show-ref --verify --quiet "refs/heads/${package_branch}"; then
        error "${package_branch} exists locally but not on origin, it needs to be pushed or deleted manually."
        git checkout ${package_files}
        return 1
      fi
      status "${package_shortname}: updating to ${package_version}..."
      push_update_branch -b || exit 1
    else
      git checkout ${package_files}
    fi
    gh pr create --repo "${repo}" --head "${package_branch}" --base "master" --title "Update ${package_shortname} to ${package_version}" --body "Update ${package_shortname} to ${package_version}" || exit 1
    return 0
  fi

  # An open update pull request conflicts when master changed the same line, for example when an update to an earlier version was merged.
  # Recreate the branch from master so it can still be merged.
  pr_mergeable=$(gh pr list --repo "${repo}" --head "${package_branch}" --state open --json mergeable --jq '.[0].mergeable // ""')
  if ! [ "${pr_mergeable}" = "CONFLICTING" ]; then
    status "Skipping ${package_shortname} (${package_files}), pull request for version ${package_version} already exists."
    git checkout ${package_files}
    return 0
  fi

  # Only recreate branches with just the generated commit and changes, so commits and edits added by hand aren't lost.
  git fetch origin "${package_branch}" >/dev/null 2>&1 || exit 1
  branch_head=$(git rev-parse "origin/${package_branch}") || exit 1
  # The local branch is reset too, so it can't have commits that aren't on origin.
  if git show-ref --verify --quiet "refs/heads/${package_branch}" && ! [ "$(git rev-parse "refs/heads/${package_branch}")" = "${branch_head}" ]; then
    error "${package_branch} conflicts with master and differs locally from origin, it needs to be resolved manually."
    git checkout ${package_files}
    return 1
  fi
  if ! update_branch_is_generated "${branch_head}"; then
    error "${package_branch} conflicts with master and has other changes, it needs to be resolved manually."
    git checkout ${package_files}
    return 1
  fi
  status "${package_shortname}: recreating ${package_branch} from master..."
  # Only overwrite the commit that was checked.
  push_update_branch -B "--force-with-lease=${package_branch}:${branch_head}" || exit 1

}

# Uses the variables from update_package.
# Checks that the branch only has the generated commit, and that it only changes the version and checksum lines that make update sets, so edits added by hand aren't lost when it's recreated.
function update_branch_is_generated() {

  local branch_head
  local merge_base
  local file

  branch_head="${1}"

  [ "$(git rev-list --count "origin/master..${branch_head}")" = "1" ] || return 1
  [ "$(git log -1 --format=%s "${branch_head}")" = "Update ${package_shortname}" ] || return 1

  merge_base=$(git merge-base origin/master "${branch_head}") || return 1

  for file in $(git diff --name-only "${merge_base}" "${branch_head}"); do
    [[ "${file}" == src/*.mk ]] || return 1
  done

  # Ignore the file headers, all other added and removed lines must be version or checksum lines.
  git diff --unified=0 "${merge_base}" "${branch_head}" | grep '^[-+]' | grep -v -e '^+++ ' -e '^--- ' | grep -v -E '^[-+][^ ]*_(VERSION|CHECKSUM) *:=' >/dev/null && return 1

  return 0

}

# Uses the variables from update_package.
# The first argument is the checkout option, -b for a new branch or -B to recreate a checked branch, the rest are passed to git push.
function push_update_branch() {

  local checkout_option

  checkout_option="${1}"
  shift

  git checkout "${checkout_option}" "${package_branch}" || return 1
  git add ${package_files} || return 1
  git commit -m "Update ${package_shortname}" ${package_files} || return 1
  git push "$@" origin "${package_branch}" || return 1
  if ! [ "$(git branch | head -1 | cut -d ' ' -f2)" = "master" ]; then
    git checkout master >/dev/null 2>&1 || return 1
  fi

}

function cleanup() {

  rm -rf log/*
  # Remove downloaded packages every month.
  if [ "$(date +%d)" = "01" ]; then
    rm -f pkg/*
  fi

}

cmds="dirname cat head tail cut sort tr grep sed rm wget curl jq git gh"
cmds_missing=
for cmd in ${cmds}; do
  which "${cmd}" >/dev/null 2>&1
  if [ $? -eq 0 ] ; then
    continue
  fi
  if [ "${cmds_missing}" = "" ]; then
    cmds_missing="${cmd}"
  else
    cmds_missing="${cmds_missing}, ${cmd}"
  fi
done

if ! [ "${cmds_missing}" = "" ]; then
  error "Missing ${cmds_missing} commands."
  exit 1
fi

dir="$(dirname "$0")"

if [ "${dir}" = "" ]; then
  error "Could not get current directory."
  exit 1
fi

if ! [ -d "${dir}" ]; then
  error "Missing ${dir}"
  exit 1
fi

if ! [ -d "${dir}/../.git" ]; then
  error "Missing ${dir}/../.git"
  exit 1
fi

if ! [ -f "${dir}/../Makefile" ]; then
  error "Missing ${dir}/../Makefile"
  exit 1
fi

# Resolve to an absolute path, dirname of . is still . when run from the tools directory.
repodir="$(cd "${dir}/.." && pwd)"

if ! [ -d "${repodir}" ]; then
  error "Missing ${repodir}."
  exit 1
fi

cd "${repodir}"
if [ $? -ne 0 ]; then
  error "Could not change directory to ${repodir}."
  exit 1
fi

repo="${GITHUB_REPOSITORY}"
if [ "${repo}" = "" ]; then
  repo=$(git config --get remote.origin.url | sed 's,^https://github\.com/,,g' | sed 's,^git@github\.com:,,g' | sed 's/\.git$//g')
fi
if [ "${repo}" = "" ]; then
  error "Could not get repo name."
  exit 1
fi

git status >/dev/null
if [ $? -ne 0 ]; then
  error "Git status failed."
  exit 1
fi

gh auth status >/dev/null
if [ $? -ne 0 ]; then
  error "Missing GitHub login."
  exit 1
fi

gh_username=$(gh api user --jq '.login' 2>/dev/null)
if [ "${gh_username}" = "" ] && [ -f ~/.config/gh/hosts.yml ]; then
  gh_username=$(sed -n 's,^[ ]*user: \(.*\)$,\1,p' ~/.config/gh/hosts.yml | head -1)
fi
if [ "${gh_username}" = "" ]; then
  error "Missing GitHub username."
  exit 1
fi

update_repo
merge_prs

update_repo
update_packages
failed=$?

update_repo

cleanup

exit ${failed}
