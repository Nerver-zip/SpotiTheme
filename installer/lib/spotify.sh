#!/usr/bin/env bash
verify_spotify() {
    local info version code
    info="$(adb_device shell dumpsys package com.spotify.music)" || die 'Could not inspect Spotify on the device.'
    info="${info//$'\r'/}"
    version="$(sed -n '/^[[:space:]]*versionName=/{s/^[[:space:]]*versionName=//p; q;}' <<<"$info")"
    code="$(sed -n '/^[[:space:]]*versionCode=[0-9]/{s/^[[:space:]]*versionCode=\([0-9]*\).*/\1/p; q;}' <<<"$info")"
    [[ "$version" == 9.1.86.2432 && "$code" == 146555520 ]] || die "Spotify must be 9.1.86.2432 / 146555520; found $version / $code."
    say "Spotify: $version ($code)"
}
extract_spotify() {
    local path name local_dest
    mkdir -p "$WORK/original"
    INPUT_APKS=()
    while IFS= read -r path; do
        path="${path#package:}"; path="${path%$'\r'}"
        [[ -n "$path" ]] || continue
        [[ "$path" == /*.apk ]] || die 'Invalid APK path from PackageManager.'
        name="${path##*/}"
        [[ ! -e "$WORK/original/$name" ]] || die 'Duplicate split APK filename.'
        local_dest="$WORK/original/$name"
        if command -v cygpath >/dev/null 2>&1; then
            MSYS2_ARG_CONV_EXCL='*' adb_device pull "$path" "$(cygpath -w "$local_dest")" >/dev/null || die "Could not extract Spotify APK: $name"
        else
            adb_device pull "$path" "$local_dest" >/dev/null || die "Could not extract Spotify APK: $name"
        fi
    done < <(adb_device shell pm path --user 0 com.spotify.music)
    [[ -s "$WORK/original/base.apk" ]] || die 'Spotify base APK was not extracted.'
    INPUT_APKS=("$WORK/original/base.apk")
    for path in "$WORK/original/"*.apk; do
        [[ "$path" == "$WORK/original/base.apk" ]] || INPUT_APKS+=("$path")
    done
    say "Saved ${#INPUT_APKS[@]} original APKs in $WORK/original"
}
