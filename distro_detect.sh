#!/bin/bash
# Wise Linux Studio - Reusable Host Distro Detection Helper
# Classifies host OS via /etc/os-release into:
#   fedora | debian | arch | unsupported
# Can be sourced by other scripts or executed directly.

detect_distro() {
    local os_id="" os_like=""
    if [[ -r /etc/os-release ]]; then
        eval "$(
            ID=""
            ID_LIKE=""
            # shellcheck disable=SC1091
            . /etc/os-release 2>/dev/null || true
            printf 'os_id=%q\nos_like=%q\n' "${ID,,}" "${ID_LIKE,,}"
        )"
    fi

    if [[ "$os_id" == "fedora" ]] || [[ " $os_like " == *" fedora "* ]]; then
        echo "fedora"
    elif [[ "$os_id" == "debian" || "$os_id" == "ubuntu" || "$os_id" == "linuxmint" || "$os_id" == "pop" || "$os_id" == "elementary" || "$os_id" == "zorin" ]] || \
         [[ " $os_like " == *" debian "* || " $os_like " == *" ubuntu "* ]]; then
        echo "debian"
    elif [[ "$os_id" == "arch" || "$os_id" == "endeavouros" || "$os_id" == "manjaro" || "$os_id" == "cachyos" || "$os_id" == "garuda" ]] || \
         [[ " $os_like " == *" arch "* ]]; then
        echo "arch"
    else
        echo "unsupported"
    fi
}

get_distro_pretty_name() {
    local pretty=""
    if [[ -r /etc/os-release ]]; then
        eval "$(
            PRETTY_NAME=""
            NAME=""
            ID=""
            # shellcheck disable=SC1091
            . /etc/os-release 2>/dev/null || true
            printf 'pretty=%q\n' "${PRETTY_NAME:-${NAME:-${ID:-Linux}}}"
        )"
    fi
    echo "${pretty:-Linux}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    detect_distro
fi
