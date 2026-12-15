# shellcheck shell=sh
if [ -x /home/linuxbrew/.linuxbrew/bin/brew ] && [ "$(id -u)" -ne 0 ]; then
    eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
fi
