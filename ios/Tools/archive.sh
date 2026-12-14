#!/bin/sh
# Archive locally. Only a deployment explicitly marked production uploads symbols.
set -eu
cd "$(dirname "$0")/.."
archive=${1:?Pass an absolute path ending in .xcarchive}
case "$archive" in
    /*.xcarchive) ;;
    *) echo 'Expected an absolute .xcarchive path' >&2; exit 1 ;;
esac

environment=development
if [ "${SENTRY_ENVIRONMENT:-}" = production ]; then
    environment=production
    : "${SENTRY_IOS_DSN:?Supply the production iOS DSN}"
    : "${SENTRY_AUTH_TOKEN:?Supply a symbol upload token}"
    command -v sentry >/dev/null
elif [ -z "${SENTRY_IOS_DSN+x}" ] && [ -f .env.local ]; then
    SENTRY_IOS_DSN=$(sed -n 's/^SENTRY_IOS_DSN=//p' .env.local)
fi

# Leave the optional Xcode configuration in effect unless explicitly overridden.
set --
if [ -n "${SENTRY_IOS_DSN+x}" ]; then
    set -- "SENTRY_IOS_DSN=$SENTRY_IOS_DSN"
fi

# The upload token is only for the CLI, never the Xcode build.
env -u SENTRY_AUTH_TOKEN xcodebuild archive -quiet -project CurbWatch.xcodeproj \
    -scheme CurbWatch -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$archive" SENTRY_ENVIRONMENT="$environment" "$@"

if [ "$environment" = production ]; then
    SENTRY_ORG=curbwatch SENTRY_PROJECT=curbwatch-ios \
        sentry debug-files upload --wait "$archive/dSYMs"
fi
