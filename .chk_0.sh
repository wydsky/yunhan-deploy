set -euo pipefail
[ -n "${SSH_PRIVATE_KEY}" ] || { echo "缺少 secret: DEPLOY_SSH_KEY" >&2; exit 1; }
[ -n "${SSH_HOST}" ] || { echo "缺少 secret: DEPLOY_HOST" >&2; exit 1; }
install -d -m 700 ~/.ssh
printf '%s\n' "${SSH_PRIVATE_KEY}" > ~/.ssh/deploy_key
chmod 600 ~/.ssh/deploy_key
ssh-keyscan -p "${SSH_PORT:-22}" -H "${SSH_HOST}" >> ~/.ssh/known_hosts
