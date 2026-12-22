#!/usr/bin/env bash
set -Eeuo pipefail

all_services=(
    fin_analytics_assetevaluation
    fin_analytics_board
    fin_analytics_correlation
    fin_analytics_optimization_1
    fin_analytics_optimization_2
    fin_analytics_pvs
)

usage() {
    echo "Usage: $0 [SERVICE]"
    echo "Omit SERVICE to deploy all analytics workers. Available services:"
    printf '  %s\n' "${all_services[@]}"
    echo
    echo "Environment overrides:"
    echo "  ANALYTICS_DEPLOY_ROOT    Deployment directory (default: /home/docker/fin_analytics)"
    echo "  ANALYTICS_REPO_URL       Git repository URL"
    echo "  ANALYTICS_DEPLOY_BRANCH  Git branch to deploy (default: main)"
}

if [[ ${#} -eq 1 && ( "${1}" == "--help" || "${1}" == "-h" ) ]]; then
    usage
    exit 0
fi
if [[ ${#} -gt 1 ]]; then
    usage >&2
    exit 2
fi

services=("${all_services[@]}")
if [[ ${#} -eq 1 ]]; then
    valid=false
    for service in "${all_services[@]}"; do
        if [[ "${1}" == "${service}" ]]; then
            valid=true
            break
        fi
    done
    if [[ "${valid}" != true ]]; then
        echo "Unknown deployment service: ${1}" >&2
        usage >&2
        exit 2
    fi
    services=("${1}")
fi

DEPLOY_ROOT="${ANALYTICS_DEPLOY_ROOT:-/home/docker/fin_analytics}"
REPO_URL="${ANALYTICS_REPO_URL:-https://github.com/wofuerGitHub/fin_analytics.git}"
BRANCH="${ANALYTICS_DEPLOY_BRANCH:-main}"
REPO="${DEPLOY_ROOT}/repo"
CONFIG_FILE="${DEPLOY_ROOT}/config.json"
LOG_FILE="${DEPLOY_ROOT}/fin_analytics.log"
COMPOSE_PROJECT="fin"

for command in git docker; do
    command -v "${command}" >/dev/null || {
        echo "Missing required command: ${command}" >&2
        exit 1
    }
done
docker compose version >/dev/null

mkdir -p "${DEPLOY_ROOT}"
DEPLOY_ROOT="$(cd "${DEPLOY_ROOT}" && pwd -P)"
REPO="${DEPLOY_ROOT}/repo"
CONFIG_FILE="${DEPLOY_ROOT}/config.json"
LOG_FILE="${DEPLOY_ROOT}/fin_analytics.log"

if [[ ! -r "${CONFIG_FILE}" ]]; then
    echo "Missing or unreadable deployment configuration: ${CONFIG_FILE}" >&2
    echo "Copy config.json to the deployment directory before running this script." >&2
    exit 1
fi
touch "${LOG_FILE}"

git_clone_or_update() {
    local url="${1}" branch="${2}" target="${3}"

    if [[ ! -e "${target}" ]]; then
        git clone --branch "${branch}" -- "${url}" "${target}"
        return
    fi
    if [[ ! -d "${target}/.git" ]]; then
        echo "${target} is not a Git checkout; refusing to overwrite it" >&2
        return 1
    fi
    if [[ -n "$(git -C "${target}" status --porcelain)" ]]; then
        echo "${target} has uncommitted changes; refusing to update it" >&2
        return 1
    fi
    if [[ "$(git -C "${target}" branch --show-current)" != "${branch}" ]]; then
        echo "${target} is not on branch ${branch}; refusing to update it" >&2
        return 1
    fi

    git -C "${target}" remote set-url origin "${url}"
    git -C "${target}" pull --ff-only origin "${branch}"
}

dockerfile_for_service() {
    case "${1}" in
        fin_analytics_assetevaluation) echo "docker_analyze_assetevaluation" ;;
        fin_analytics_board) echo "docker_analyze_board" ;;
        fin_analytics_correlation) echo "docker_analyze_correlation" ;;
        fin_analytics_optimization_1) echo "docker_analyze_optimization_1" ;;
        fin_analytics_optimization_2) echo "docker_analyze_optimization_2" ;;
        fin_analytics_pvs) echo "docker_analyze_pvs" ;;
        *)
            echo "No Dockerfile mapping for service: ${1}" >&2
            return 1
            ;;
    esac
}

if ! git_clone_or_update "${REPO_URL}" "${BRANCH}" "${REPO}"; then
    echo "Failed to clone or update the analytics repository." >&2
    echo "For a private repository, set ANALYTICS_REPO_URL to an authenticated HTTPS or SSH URL." >&2
    exit 1
fi

for service in "${services[@]}"; do
    dockerfile="$(dockerfile_for_service "${service}")"
    echo "Building ${service} from ${dockerfile}..."
    build_command=(
        docker build
        --pull
        --rm
        -f "${REPO}/${dockerfile}"
        -t "${service}:latest"
        "${REPO}"
    )
    "${build_command[@]}"
done

export ANALYTICS_CONFIG_PATH="${CONFIG_FILE}"
export ANALYTICS_LOG_PATH="${LOG_FILE}"

compose=(
    docker compose
    --project-name "${COMPOSE_PROJECT}"
    --project-directory "${REPO}"
    -f "${REPO}/src/docker/docker-compose_analytics.yml"
)

"${compose[@]}" config --quiet

remove_legacy_name_conflict() {
    local service="${1}"
    local container_id project_label service_label

    container_id="$(docker ps -aq --filter "name=^/${service}$")"
    if [[ -z "${container_id}" ]]; then
        return
    fi

    project_label="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "${container_id}")"
    service_label="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "${container_id}")"

    if [[ "${project_label}" != "${COMPOSE_PROJECT}" || "${service_label}" != "${service}" ]]; then
        echo "Removing conflicting legacy container ${service} (${container_id:0:12})..."
        docker rm -f "${container_id}" >/dev/null
    fi
}

for service in "${services[@]}"; do
    remove_legacy_name_conflict "${service}"
done

echo "Starting analytics containers..."
if [[ ${#} -eq 1 ]]; then
    "${compose[@]}" up -d --no-build --no-deps --force-recreate "${services[@]}"
else
    "${compose[@]}" up -d --no-build --force-recreate "${services[@]}"
fi

sleep 10
for service in "${services[@]}"; do
    container_id="$("${compose[@]}" ps -q "${service}")"
    if [[ -z "${container_id}" ]]; then
        echo "Deployment check failed: no container found for ${service}." >&2
        exit 1
    fi

    container_state="$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' "${container_id}")"
    if [[ "${container_state}" != "running 0" ]]; then
        echo "Deployment check failed: ${service} state is '${container_state}'." >&2
        echo "Inspect it with: docker logs ${service}" >&2
        exit 1
    fi
done

echo "Deployment successful: ${services[*]}"
