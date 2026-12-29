#!/bin/bash

################################################################################
# Shared Catalog Release Library
# Generic functions for downloading assets, updating catalogs, and releasing
# Uses Python for JSON operations (no jq dependency)
################################################################################

set -e

CATALOG_LIBRARY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CATALOG_LIBRARY_REPO_ROOT="$(dirname "$CATALOG_LIBRARY_DIR")"

################################################################################
# Dry-Run Configuration
################################################################################

CATALOG_DRY_RUN="${CATALOG_DRY_RUN:-0}"

function _dry_run_msg() {
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        echo "[DRY-RUN] $@"
    fi
}

function _run_cmd() {
    local cmd="$1"
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        _dry_run_msg "Would execute: $cmd"
        return 0
    else
        eval "$cmd"
    fi
}

function _skip_in_dry_run() {
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        _dry_run_msg "Skipping: $1"
        return 0
    fi
    return 1
}

################################################################################
# Manual Commit Configuration
################################################################################

CATALOG_NO_COMMIT="${CATALOG_NO_COMMIT:-0}"

function _no_commit_msg() {
    if [ "$CATALOG_NO_COMMIT" = "1" ]; then
        echo "[NO-COMMIT] $@"
    fi
}

################################################################################
# JSON Helper (using Python)
################################################################################

function _json_get() {
    local file="$1"
    local path="$2"
    python3 -c "import json; data=json.load(open('$file')); exec('result=data' + ''.join(f\"['{p}']\" if not p.startswith('[') else f\"[{p}]\" for p in '$path'.split('.'))); print(json.dumps(result) if not isinstance(result, str) else result)"
}

function _json_get_array() {
    local file="$1"
    local path="$2"
    python3 -c "import json; data=json.load(open('$file')); exec('result=data' + ''.join(f\"['{p}']\" if not p.startswith('[') else f\"[{p}]\" for p in '$path'.split('.'))); [print(item) for item in result]"
}

function _catalog_manifest_repo_root() {
    local manifest_file="$1"
    local repo_root

    repo_root=$(python3 -c "import json; print(json.load(open('$manifest_file'))['catalog']['repo_root'])") || return 1
    repo_root="${repo_root//\{REPO_ROOT\}/$CATALOG_LIBRARY_REPO_ROOT}"
    printf '%s\n' "$repo_root"
}

function _catalog_resolve_team_name() {
    local branch_template="$1"

    if [[ "$branch_template" != *"{TEAM_NAME}"* ]]; then
        return 0
    fi

    if [ -z "${TEAM_NAME:-}" ]; then
        if ! read -r -p "Enter team name for the release branch: " TEAM_NAME; then
            echo "ERROR: A team name is required for branch template: $branch_template" >&2
            return 1
        fi
    fi

    if [ -z "$TEAM_NAME" ]; then
        echo "ERROR: Team name cannot be empty" >&2
        return 1
    fi

    if ! git check-ref-format --branch "team/$TEAM_NAME/placeholder/release" >/dev/null 2>&1; then
        echo "ERROR: Invalid team name for a Git branch: $TEAM_NAME" >&2
        return 1
    fi

    export TEAM_NAME
}

function _catalog_pull_request_url() {
    local branch="$1"
    local repo_remote
    local repo_url

    repo_remote=$(git config --get remote.origin.url) || return 1
    case "$repo_remote" in
        https://github.com/*) repo_url="${repo_remote#https://github.com/}" ;;
        http://github.com/*) repo_url="${repo_remote#http://github.com/}" ;;
        ssh://git@github.com/*) repo_url="${repo_remote#ssh://git@github.com/}" ;;
        git@github.com:*) repo_url="${repo_remote#git@github.com:}" ;;
        git://github.com/*) repo_url="${repo_remote#git://github.com/}" ;;
        *)
            echo "ERROR: Cannot generate GitHub PR URL from remote: $repo_remote" >&2
            return 1
            ;;
    esac
    repo_url="${repo_url%.git}"
    printf 'https://github.com/%s/pull/new/%s\n' "$repo_url" "$branch"
}

################################################################################
# Environment & Validation
################################################################################

function catalog_check_environment() {
    local required_vars=("artifactory_key")
    
    for var in "${required_vars[@]}"; do
        if [ -z "${!var}" ]; then
            echo "ERROR: Required environment variable '$var' is not set"
            return 1
        fi
    done
    
    echo "✓ Environment check passed"
    return 0
}

function catalog_validate_manifest() {
    local manifest_file="$1"
    
    if [ ! -f "$manifest_file" ]; then
        echo "ERROR: Manifest file not found: $manifest_file"
        return 1
    fi
    
    # Validate JSON syntax
    if ! python3 -m json.tool < "$manifest_file" > /dev/null 2>&1; then
        echo "ERROR: Manifest is not valid JSON"
        return 1
    fi
    
    # Check for required manifest keys
    local required_keys=("app_name" "package" "catalog" "release" "artifacts" "platforms")
    for key in "${required_keys[@]}"; do
        if ! python3 -c "import json; data=json.load(open('$manifest_file')); data['$key']" 2>/dev/null; then
            echo "ERROR: Manifest missing required key: $key"
            return 1
        fi
    done
    
    echo "✓ Manifest validation passed"
    return 0
}

################################################################################
# Asset Download
################################################################################

function catalog_download_assets() {
    local manifest_file="$1"
    local version="$2"
    
    if [ -z "$manifest_file" ] || [ -z "$version" ]; then
        echo "Usage: catalog_download_assets <manifest_file> <version>"
        return 1
    fi
    
    # Parse manifest using Python
    local manifest_data=$(python3 << PYEOF
import json
with open('$manifest_file') as f:
    data = json.load(f)
print(json.dumps({
    'repo_root': data['catalog']['repo_root'],
    'package': data['package'],
    'asset_path': data['catalog']['asset_path_template'],
    'source': data['artifacts'].get('source', 'artifactory'),
    'local_path': data['artifacts'].get('local_path', ''),
    'base_url': data['artifacts']['base_url'],
    'files': [f['name'] for f in data['artifacts']['files']]
}))
PYEOF
)
    
    local repo_root=$(_catalog_manifest_repo_root "$manifest_file")
    local package=$(echo "$manifest_data" | python3 -c "import sys, json; print(json.load(sys.stdin)['package'])")
    local asset_path=$(echo "$manifest_data" | python3 -c "import sys, json; print(json.load(sys.stdin)['asset_path'])")
    local source=$(echo "$manifest_data" | python3 -c "import sys, json; print(json.load(sys.stdin)['source'])")
    local local_path=$(echo "$manifest_data" | python3 -c "import sys, json; print(json.load(sys.stdin)['local_path'])")
    local local_path="${CATALOG_LOCAL_ARTIFACT:-$local_path}"
    local base_url=$(echo "$manifest_data" | python3 -c "import sys, json; print(json.load(sys.stdin)['base_url'])")
    local token="${artifactory_key:-}"

    if [ "$source" = "artifactory" ]; then
        catalog_check_environment || return 1
    elif [ "$source" != "local" ]; then
        echo "ERROR: Unsupported artifact source: $source"
        return 1
    fi
    
    # Construct target directory
    local target_dir="${repo_root}/${asset_path//\{PACKAGE\}/$package}"
    target_dir="${target_dir//\{VERSION\}/$version}"
    
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        _dry_run_msg "Would download assets to: $target_dir"
    else
        mkdir -p "$target_dir"
    fi
    
    echo "Downloading assets to: $target_dir"
    
    # Download each artifact file
    echo "$manifest_data" | python3 -c "import sys, json; files = json.load(sys.stdin)['files']; [print(f) for f in files]" | while read -r file_template; do
        local filename="${file_template//x.x.x/$version}"
        if [ "$source" = "local" ] && [ -n "${CATALOG_LOCAL_ARTIFACT:-}" ]; then
            filename="$(basename "$local_path")"
        fi
        local url="${base_url//x.x.x/$version}${filename}"
        local tempfile="${target_dir}/${filename}.temp"
        local target_file="${target_dir}/${filename}"
        
        echo "  Downloading: $filename"
        
        if [ "$CATALOG_DRY_RUN" = "1" ]; then
            if [ "$source" = "local" ]; then
                if [[ "$local_path" = /* ]]; then
                    _dry_run_msg "Would copy: ${local_path} → $target_file"
                else
                    _dry_run_msg "Would copy: ${repo_root}/${local_path} → $target_file"
                fi
            else
                _dry_run_msg "Would download: $url → $target_file"
            fi
        elif [ "$source" = "local" ]; then
            local source_file="$local_path"
            if [[ "$source_file" != /* ]]; then
                source_file="${repo_root}/${source_file}"
            fi
            if [ ! -f "$source_file" ]; then
                echo "    ✗ Local artifact not found: $source_file"
                return 1
            fi
            cp "$source_file" "$target_file"
            echo "    ✓ $source_file"
        else
            response=$(curl -H "X-JFrog-Art-Api: $token" -s -w "%{http_code}" -o "$tempfile" "$url" 2>&1)
            
            if [ "$response" = "200" ]; then
                mv "$tempfile" "$target_file"
                echo "    ✓ $url"
            else
                echo "    ✗ Failed (HTTP $response): $url"
                rm -f "$tempfile"
                return 1
            fi
        fi
    done
    
    echo "✓ Assets downloaded successfully"
    return 0
}

################################################################################
# Catalog Update
################################################################################

function catalog_update_json() {
    local manifest_file="$1"
    local version="$2"
    local update_date="$3"
    
    if [ -z "$manifest_file" ] || [ -z "$version" ] || [ -z "$update_date" ]; then
        echo "Usage: catalog_update_json <manifest_file> <version> <update_date>"
        return 1
    fi
    
    local repo_root=$(_catalog_manifest_repo_root "$manifest_file")
    local index_file="${repo_root}/$(python3 -c "import json; print(json.load(open('$manifest_file'))['catalog']['index_file'])")"
    local package=$(python3 -c "import json; print(json.load(open('$manifest_file'))['package'])")
    local asset_path_template=$(python3 -c "import json; print(json.load(open('$manifest_file'))['catalog']['asset_path_template'])")
    local release_notes_enabled=$(python3 -c "import json; print('1' if json.load(open('$manifest_file'))['catalog'].get('release_notes') is True else '0')")
    
    if [ ! -f "$index_file" ]; then
        echo "ERROR: Catalog file not found: $index_file"
        return 1
    fi
    
    echo "Updating catalog: $index_file"
    
    # Create a temporary backup
    local backup_file="${index_file}.backup"
    
    if ! _skip_in_dry_run "Creating backup"; then
        cp "$index_file" "$backup_file"
    fi
    
    # Read platforms from manifest
    local platforms=$(python3 -c "import json; data=json.load(open('$manifest_file')); [print(p) for p in data['platforms']]")
    
    # Update using Python script
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        _dry_run_msg "Would update catalog with:"
        _dry_run_msg "  Version: $version"
        _dry_run_msg "  Date: $update_date"
        _dry_run_msg "  Platforms:"
        echo "$platforms" | while read -r p; do
            if [ -n "$p" ]; then
                _dry_run_msg "    - $p"
                if [ "$release_notes_enabled" = "1" ]; then
                    release_notes_dir="${asset_path_template//\{PACKAGE\}/$package}"
                    release_notes_dir="${release_notes_dir//\{VERSION\}/$version}"
                    release_notes_dir="${release_notes_dir%/}/"
                    if [ -f "${repo_root}/${release_notes_dir}release-notes-${p}.json" ]; then
                        _dry_run_msg "      Release notes file found: release-notes-${p}.json"
                    else
                        _dry_run_msg "      No release notes file found; releaseNotes will be removed"
                    fi
                fi
            fi
        done
    else
        python3 << PYEOF
import json
import os
import re

# Load files
with open('$index_file') as f:
    catalog = json.load(f)
with open('$manifest_file') as f:
    manifest = json.load(f)

platforms = [platform for platform in """$platforms""".split('\n') if platform]
release_notes_enabled = '$release_notes_enabled' == '1'
catalog_base_url = 'https://pegasystems.github.io/pega-dev-components'

def update_release_notes(version_entry, platform):
    if not release_notes_enabled:
        return
    asset_dir = manifest['catalog']['asset_path_template']
    asset_dir = asset_dir.replace('{PACKAGE}', pkg['package']).replace('{VERSION}', '$version').strip('/')
    filename = f'release-notes-{platform}.json'
    relative_path = os.path.join(asset_dir, filename)
    file_path = os.path.join('$repo_root', relative_path)
    if os.path.isfile(file_path):
        release_notes_url = f'{catalog_base_url}/{relative_path.replace(os.sep, "/")}'
        version_entry['releaseNotes'] = [{
            'name': 'RELEASE_NOTES',
            'url': release_notes_url
        }]
        print(f'  Release notes for {platform}: {release_notes_url}')
    else:
        version_entry.pop('releaseNotes', None)
        print(f'WARNING: No release notes file found for {platform} at {file_path}; releaseNotes link removed')

# Find the package
pkg = next((entry for entry in catalog['packages'] if entry['package'] == '$package'), None)
if pkg is None:
    pkg = {
        'name': manifest['catalog'].get('package_name', manifest['app_name']),
        'package': '$package',
        'versions': []
    }
    catalog['packages'].append(pkg)

    for platform in platforms:
        files = manifest['artifacts']['files']
        artifact = next((item['name'] for item in files if platform in item['platforms']), None)
        if artifact is None:
            raise ValueError(f'No artifact configured for platform {platform}')
        filename = artifact.replace('x.x.x', '$version')
        version_entry = {
            'platformVersion': platform,
            'latestVersion': '$version',
            'updateDate': '$update_date',
            'binaries': [{
                'name': 'MAIN',
                'url': f'https://pegasystems.github.io/pega-dev-components/assets/components/{pkg["package"]}/$version/{filename}?download='
            }]
        }
        if manifest['catalog'].get('documentation_url'):
            version_entry['documentation'] = [{
                'name': 'README',
                'url': manifest['catalog']['documentation_url']
            }]
        update_release_notes(version_entry, platform)
        pkg['versions'].append(version_entry)
else:
    for version_entry in pkg['versions']:
        if version_entry['platformVersion'] not in platforms:
            continue

        print('  Updating platform: ' + version_entry['platformVersion'])
        version_entry['latestVersion'] = '$version'
        version_entry['updateDate'] = '$update_date'
        for binary in version_entry['binaries']:
            binary['url'] = re.sub(r'/' + re.escape(pkg['package']) + r'/[^/]+/', f'/{pkg["package"]}/$version/', binary['url'])
            binary['url'] = re.sub(r'-\d+\.\d+\.\d+(-)', rf'-$version\1', binary['url'])
        update_release_notes(version_entry, version_entry['platformVersion'])

# Write updated catalog
with open('$index_file', 'w') as f:
    json.dump(catalog, f, indent=4)
PYEOF
    fi
    
    echo "✓ Catalog updated successfully"
    return 0
}

function catalog_update_subpackage_json() {
    local manifest_file="$1"
    local version="$2"
    local update_date="$3"

    if [ -z "$manifest_file" ] || [ -z "$version" ] || [ -z "$update_date" ]; then
        echo "Usage: catalog_update_subpackage_json <manifest_file> <version> <update_date>"
        return 1
    fi

    local repo_root=$(_catalog_manifest_repo_root "$manifest_file")
    local index_file="${repo_root}/$(python3 -c "import json; print(json.load(open('$manifest_file'))['catalog']['index_file'])")"
    local package=$(python3 -c "import json; print(json.load(open('$manifest_file'))['package'])")
    local parent_package=$(python3 -c "import json; print(json.load(open('$manifest_file'))['catalog']['subpackage_of'])")

    if [ ! -f "$index_file" ]; then
        echo "ERROR: Catalog file not found: $index_file"
        return 1
    fi

    echo "Updating Blueprint subcomponent in catalog: $index_file"

    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        _dry_run_msg "Would add or update $package beneath $parent_package for each configured platform"
        return 0
    fi

    cp "$index_file" "${index_file}.backup"
    python3 << PYEOF
import json

with open('$manifest_file') as f:
    manifest = json.load(f)
with open('$index_file') as f:
    catalog = json.load(f)

parent = next((entry for entry in catalog['packages'] if entry['package'] == '$parent_package'), None)
if parent is None:
    raise ValueError('Parent package not found: $parent_package')

artifact = '$CATALOG_LOCAL_ARTIFACT' if '$CATALOG_LOCAL_ARTIFACT' else manifest['artifacts']['files'][0]['name'].replace('x.x.x', '$version')
artifact = artifact.rsplit('/', 1)[-1]
url = 'https://pegasystems.github.io/pega-dev-components/assets/components/$package/$version/' + artifact + '?download='

for platform in manifest['platforms']:
    platform_entry = next((entry for entry in parent['versions'] if entry['platformVersion'] == platform), None)
    if platform_entry is None:
        raise ValueError(f'Parent package does not support platform {platform}')

    subpackages = platform_entry.setdefault('subpackages', [])
    subpackage = next((entry for entry in subpackages if entry['package'] == '$package'), None)
    if subpackage is None:
        subpackage = {'package': '$package'}
        subpackages.append(subpackage)

    subpackage['version'] = '$version'
    subpackage['prerequisites'] = manifest['catalog']['prerequisites']
    subpackage['binaries'] = [{'name': 'MAIN', 'url': url}]

with open('$index_file', 'w') as f:
    json.dump(catalog, f, indent=4)
PYEOF

    echo "✓ Blueprint subcomponent updated successfully"
    return 0
}

################################################################################
# Verification
################################################################################

function catalog_verify_render() {
    local repo_root="$1"
    local version="$2"
    local port="${3:-8000}"
    
    if [ -z "$repo_root" ] || [ -z "$version" ]; then
        echo "Usage: catalog_verify_render <repo_root> <version> [port]"
        return 1
    fi
    
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        _dry_run_msg "Would start HTTP server on port $port and verify version $version"
        _dry_run_msg "Would test catalog API for: \"latestVersion\": \"$version\""
        echo "✓ Catalog verification skipped (dry-run mode)"
        return 0
    fi
    
    echo "Starting HTTP server on port $port..."
    cd "$repo_root"
    timeout 15 python3 -m http.server "$port" > /tmp/catalog_server.log 2>&1 &
    local server_pid=$!
    
    sleep 2
    
    # Test API endpoint
    echo "Testing catalog API..."
    if ! curl -s "http://localhost:$port/index.json" | grep -q "\"latestVersion\": \"$version\""; then
        echo "ERROR: Version $version not found in rendered catalog"
        kill $server_pid 2>/dev/null || true
        return 1
    fi
    
    echo "✓ Catalog renders correctly with version $version"
    
    # Clean up server
    kill $server_pid 2>/dev/null || true
    sleep 1
    
    return 0
}

################################################################################
# Git Workflow
################################################################################

function catalog_git_workflow() {
    local repo_root="$1"
    local version="$2"
    local work_item="$3"
    local package="$4"
    local branch_template="$5"
    local commit_template="$6"
    
    if [ -z "$repo_root" ] || [ -z "$version" ] || [ -z "$work_item" ] || [ -z "$package" ] || [ -z "$branch_template" ] || [ -z "$commit_template" ]; then
        echo "Usage: catalog_git_workflow <repo_root> <version> <work_item> <package> <branch_template> <commit_template>"
        return 1
    fi
    
    cd "$repo_root"
    
    # Construct branch name and commit message
    local branch="${branch_template//\{VERSION\}/$version}"
    branch="${branch//\{TEAM_NAME\}/${TEAM_NAME:-}}"
    local commit_msg="${commit_template//\{VERSION\}/$version}"
    commit_msg="${commit_msg//\{WORK_ITEM\}/$work_item}"
    commit_msg="${commit_msg//\{PACKAGE\}/$package}"
    
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        _dry_run_msg "Would create release branch: $branch"
        _dry_run_msg "Would stage all changes"
        _dry_run_msg "Would commit with message: $commit_msg"
        _dry_run_msg "Would push to remote: origin/$branch"
        
        # Generate PR URL for preview
        local pr_url
        pr_url=$(_catalog_pull_request_url "$branch") || return 1
        
        echo ""
        echo "✓ Git workflow preview complete"
        echo "Preview PR URL: $pr_url"
        echo ""
        return 0
    fi
    
    echo "Creating release branch: $branch"
    git checkout -b "$branch" || { echo "ERROR: Failed to create branch"; return 1; }
    
    echo "Staging changes..."
    git add -A
    
    # Handle no-commit mode - skip commit and push
    if [ "$CATALOG_NO_COMMIT" = "1" ]; then
        _no_commit_msg "Skipping commit and push"
        echo ""
        echo "✓ Changes staged locally in branch: $branch"
        echo ""
        echo "To commit and push, run:"
        echo "  git commit -m '$commit_msg'"
        echo "  git push -u origin $branch"
        echo ""
        return 0
    fi
    
    # Check if there are changes to commit
    if ! git diff --cached --quiet; then
        echo "Committing: $commit_msg"
        git commit -m "$commit_msg"
    else
        echo "WARNING: No changes to commit"
        return 1
    fi
    
    echo "Pushing to remote..."
    git push -u origin "$branch"
    
    # Generate PR URL
    local pr_url
    pr_url=$(_catalog_pull_request_url "$branch") || return 1
    
    echo ""
    echo "✓ Git workflow completed"
    echo "PR URL: $pr_url"
    echo ""
    
    return 0
}

################################################################################
# Complete Release Workflow
################################################################################

function catalog_release() {
    local manifest_file="$1"
    local version="$2"
    local work_item="$3"
    local update_date="$4"
    
    if [ -z "$manifest_file" ] || [ -z "$version" ] || [ -z "$work_item" ] || [ -z "$update_date" ]; then
        echo "Usage: catalog_release <manifest_file> <version> <work_item> <update_date>"
        echo ""
        echo "Example:"
        echo "  catalog_release manifests/blueprint.json 0.2.11 RLS-36424 2026-04-17"
        return 1
    fi
    
    local dry_run_label=""
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        dry_run_label=" [DRY-RUN]"
    fi
    
    local no_commit_suffix=""
    if [ "$CATALOG_NO_COMMIT" = "1" ]; then
        no_commit_suffix=" [NO-COMMIT]"
    fi
    
    echo "========================================"
    echo "Catalog Release Workflow${dry_run_label}${no_commit_suffix}"
    echo "========================================"
    echo "Version: $version"
    echo "Work Item: $work_item"
    echo "Release Date: $update_date"
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        echo "Mode: DRY-RUN (no changes will be committed)"
    fi
    if [ "$CATALOG_NO_COMMIT" = "1" ]; then
        echo "Mode: NO-COMMIT (changes staged locally, no commit/push)"
    fi
    echo ""
    
    catalog_validate_manifest "$manifest_file" || return 1
    echo ""

    local repo_root
    repo_root=$(_catalog_manifest_repo_root "$manifest_file") || return 1
    if [ ! -d "$repo_root" ]; then
        echo "ERROR: Catalog repository root does not exist: $repo_root" >&2
        return 1
    fi

    local branch_template
    branch_template=$(python3 -c "import json; print(json.load(open('$manifest_file'))['release']['branch_template'])") || return 1
    _catalog_resolve_team_name "$branch_template" || return 1
    echo ""
    
    catalog_download_assets "$manifest_file" "$version" || return 1
    echo ""
    
    local subpackage_of=$(python3 -c "import json; print(json.load(open('$manifest_file'))['catalog'].get('subpackage_of', ''))")
    if [ -n "$subpackage_of" ]; then
        catalog_update_subpackage_json "$manifest_file" "$version" "$update_date" || return 1
    else
        catalog_update_json "$manifest_file" "$version" "$update_date" || return 1
    fi
    echo ""
    
    local package=$(python3 -c "import json; print(json.load(open('$manifest_file'))['package'])")
    local commit_template=$(python3 -c "import json; print(json.load(open('$manifest_file'))['release']['commit_message_template'])")
    
    catalog_git_workflow "$repo_root" "$version" "$work_item" "$package" "$branch_template" "$commit_template" || return 1
    
    echo "========================================"
    if [ "$CATALOG_DRY_RUN" = "1" ]; then
        echo "✓ Dry-run completed successfully!"
        echo "To execute the actual release, run:"
        echo "  CATALOG_DRY_RUN=0 catalog_release $manifest_file $version $work_item $update_date"
    else
        echo "✓ Release workflow completed successfully!"
    fi
    echo "========================================"
    
    return 0
}

# Export functions for sourcing
export -f catalog_check_environment
export -f catalog_validate_manifest
export -f catalog_download_assets
export -f catalog_update_json
export -f catalog_update_subpackage_json
export -f catalog_verify_render
export -f catalog_git_workflow
export -f catalog_release
