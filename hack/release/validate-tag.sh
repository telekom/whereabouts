#!/bin/bash
# Copyright 2026 Deutsche Telekom AG
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

tag="${1:-}"

if [ -z "${tag}" ]; then
    echo "ERROR: release tag must be provided"
    exit 1
fi

id='(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)'
semver="^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-${id}(\.${id})*)?$"

if [[ ! "${tag}" =~ ${semver} ]]; then
    echo "ERROR: release tag must match SemVer 2.0.0 vMAJOR.MINOR.PATCH or vMAJOR.MINOR.PATCH-PRERELEASE"
    exit 1
fi
