#!/bin/bash
#
#  STRAWBERRY MXE GITHUB ACTION UPDATE SCRIPT
#  Copyright (C) 2022 Jonas Kvinge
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
    error "Could not pull with rebase ."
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

    update_package "${package_file}"

    if ! [ "$(git branch | head -1 | cut -d ' ' -f2)" = "master" ]; then
      git checkout master >/dev/null 2>&1
      if [ $? -ne 0 ]; then
        error "Could not checkout master branch."
        return
      fi
    fi

  done

}

function update_package() {

  local package_file
  local package_name
  local package_version
  local package_branch
  local package_shortname
  local package_files

  package_file="${1}"

  package_name=$(grep '^PKG\s*:= ' "${package_file}" | sed -e 's/^PKG\s*:= \(.*\)/\1/' || exit 1)
  if [ "${package_name}" = "" ]; then
    error "Could not get package name for ${package_file}"
    return
  fi

  package_version=$(grep '$(PKG)_VERSION\s\+:=\s\+' "${package_file}" | sed -e 's/^\$(PKG)_VERSION\s\+:=\s\+\(.*\)/\1/' || exit 1)
  if [ "${package_version}" = "" ]; then
    error "Could not get package version for ${package_file}"
    return
  fi

  # Make sure we have a checksum, otherwise the update failed.
  grep '^\$(PKG)_CHECKSUM\s\+:=\s\+$' "${package_file}" >/dev/null 2>&1
  if [ $? -eq 0 ]; then
    error "Skipping ${package_name} (${package_file}), invalid checksum."
    git checkout "${package_file}"
    return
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

  git branch | grep "${package_branch}" >/dev/null 2>&1
  if [ $? -eq 0 ]; then
    status "Skipping ${package_shortname} (${package_files}), branch for version ${package_version} already exists."
    git checkout ${package_files}
    return
  fi

  status "${package_shortname}: ${package_version}"
  git checkout -b "${package_branch}" || exit 1
  git add ${package_files} || exit 1
  git commit -m "Update ${package_shortname}" ${package_files} || exit 1
  git push origin "${package_branch}" || exit 1
  gh pr create --repo "${repo}" --head "${package_branch}" --base "master" --title "Update ${package_shortname} to ${package_version}" --body "Update ${package_shortname} to ${package_version}" || exit 1
  if ! [ "$(git branch | head -1 | cut -d ' ' -f2)" = "master" ]; then
    git checkout master >/dev/null 2>&1
    if [ $? -ne 0 ]; then
      error "Could not checkout master branch."
      exit 1
    fi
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

repodir="$(dirname "${dir}")"

if ! [ -d "${repodir}" ]; then
  error "Missing ${repodir}."
  exit 1
fi

cd "${repodir}"
if [ $? -ne 0 ]; then
  error "Could not change directory to ${repodir}."
  exit 1
fi

repo=$(git config --get remote.origin.url | cut -d ':' -f 2 | sed 's/\.git$//g')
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

gh_username=$(sed -n 's,^[ ]*user: \(.*\)$,\1,p' ~/.config/gh/hosts.yml)
if [ "${gh_username}" = "" ]; then
  error "Missing GitHub username."
  exit 1
fi

update_repo
merge_prs

update_repo
update_packages

update_repo

cleanup
