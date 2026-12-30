#!/usr/bin/env bash
normalize_host_path() {
    local path="${1:-}"
    path="${path%$'\r'}"
    if [[ -n "$path" && ! -e "$path" ]] && command -v cygpath >/dev/null 2>&1; then
        local converted=""
        converted="$(cygpath -u "$path" 2>/dev/null || true)"
        if [[ -n "$converted" ]]; then
            path="$converted"
        fi
    fi
    printf '%s\n' "$path"
}

is_windows_batch() {
    case "${1:-}" in
        *.bat|*.BAT|*.cmd|*.CMD) return 0 ;;
        *) return 1 ;;
    esac
}

is_usable_apksigner() {
    local candidate="${1:-}"
    [[ -n "$candidate" && -f "$candidate" ]] || return 1
    if [[ -x "$candidate" ]]; then
        return 0
    fi
    case "$(uname -s 2>/dev/null || true)" in
        MINGW*|MSYS*|CYGWIN*)
            is_windows_batch "$candidate"
            return
            ;;
    esac
    return 1
}

read_sdk_from_local_properties() {
    local props="$1"
    [[ -f "$props" ]] || return 0
    local raw=""
    raw="$(sed -n '/^sdk\.dir=/{s/^sdk\.dir=//p; q;}' "$props" | tr -d '\r')"
    # Gradle writes local.properties with Java .properties escaping (for example C\:\\Android\\Sdk).
    raw="${raw//\\:/:}"
    raw="${raw//\\\\/\\}"
    printf '%s\n' "$raw"
}

find_sdk_apksigner() {
    local sdk="${1:-}"
    [[ -n "$sdk" && -d "$sdk/build-tools" ]] || return 0
    local -a candidates=()
    local line=""
    while IFS= read -r line; do
        [[ -n "$line" ]] && candidates+=("$line")
    done < <( { find "$sdk/build-tools" -maxdepth 2 -type f \( -name apksigner -o -name apksigner.bat \) 2>/dev/null || true; } | sort -V )
    (( ${#candidates[@]} > 0 )) || return 0
    local best="${candidates[${#candidates[@]}-1]}"
    if [[ "$best" == *.bat && -x "${best%.bat}" ]]; then
        best="${best%.bat}"
    fi
    printf '%s\n' "$best"
}

run_apksigner() {
    if is_windows_batch "$APKSIGNER" && command -v cygpath >/dev/null 2>&1; then
        local -a args=()
        local arg=""
        for arg in "$@"; do
            if [[ "$arg" == file:* ]]; then
                args+=("file:$(cygpath -w "${arg#file:}")")
            else
                args+=("$arg")
            fi
        done
        MSYS2_ARG_CONV_EXCL='file:' "$APKSIGNER" "${args[@]}"
    else
        "$APKSIGNER" "$@"
    fi
}

verify_lspatch() {
    require_command java
    require_command python3
    require_command keytool
    if [[ -n "${APKSIGNER:-}" ]]; then
        APKSIGNER="$(normalize_host_path "$APKSIGNER")"
        is_usable_apksigner "$APKSIGNER" || die "APKSIGNER is not an executable apksigner tool: $APKSIGNER"
    else
        local candidate="" sdk="" tool=""
        for tool in apksigner apksigner.bat; do
            candidate="$(command -v "$tool" 2>/dev/null || true)"
            if is_usable_apksigner "$candidate"; then
                APKSIGNER="$candidate"
                break
            fi
        done
        if [[ -z "${APKSIGNER:-}" ]]; then
            local -a sdk_roots=()
            [[ -n "${ANDROID_HOME:-}" ]] && sdk_roots+=("$ANDROID_HOME")
            [[ -n "${ANDROID_SDK_ROOT:-}" ]] && sdk_roots+=("$ANDROID_SDK_ROOT")
            if [[ -f "$REPO/local.properties" ]]; then
                sdk="$(read_sdk_from_local_properties "$REPO/local.properties")"
                [[ -n "$sdk" ]] && sdk_roots+=("$sdk")
            fi
            for sdk in "${sdk_roots[@]}"; do
                sdk="$(normalize_host_path "$sdk")"
                candidate="$(find_sdk_apksigner "$sdk")"
                if is_usable_apksigner "$candidate"; then
                    APKSIGNER="$candidate"
                    break
                fi
            done
        fi
    fi
    is_usable_apksigner "${APKSIGNER:-}" || die 'Android SDK apksigner not found. Install Android SDK build-tools (for example 35.0.0) and set ANDROID_HOME or ANDROID_SDK_ROOT, add build-tools to PATH, or set APKSIGNER to the apksigner executable.'
    local actual
    actual="$(sha256sum "$INSTALLER/vendor/lspatch.jar" | awk '{print $1}')"
    [[ "$actual" == 34a7611692b6cda1a21e3b26cbdaab3967bb83eff4ace6be69f2cd5392bb784f ]] || die 'Vendored LSPatch checksum mismatch.'
}
install_rootless() {
    verify_lspatch
    WORK="$(mktemp -d "$REPO/.project/lspatch-install.XXXXXX")"
    extract_spotify
    mkdir -p "$WORK/patched"
    patch_split_set
    local -a patched=()
    mapfile -t patched < <(find "$WORK/patched" -maxdepth 1 -type f -name '*.apk' | sort)
    [[ ${#patched[@]} == ${#INPUT_APKS[@]} ]] || die "Patched split count differs from originals; inspect $WORK."
    validate_patched "${patched[@]}"
    say "Prepared patched APKs in $WORK/patched. Originals are preserved locally."
    say 'Replacing a store-signed Spotify requires uninstalling it, which deletes local app data and requires signing in again.'
    confirm 'Uninstall Spotify user 0 and install this patched split set?' || die "Cancelled; prepared APKs remain in $WORK."
    adb_device install -r "$MODULE_APK"
    adb_device uninstall --user 0 com.spotify.music
    if ! adb_device install-multiple "${patched[@]}"; then
        say "Installation failed. Original APKs remain at $WORK/original."
        die 'Restore using adb install-multiple with all original APKs before retrying.'
    fi
    say 'Patched Spotify installed. Open SpotiTheme to select a theme, then reopen Spotify.'
}

validate_patched() {
    local sdk apk output digest first=""
    sdk="$(adb_device shell getprop ro.build.version.sdk | tr -d '\r')"
    [[ "$sdk" =~ ^[0-9]+$ ]] || die 'Could not determine device API level.'
    for apk in "$@"; do
        output="$(run_apksigner verify --min-sdk-version "$sdk" --print-certs "$apk")" || die "Signature validation failed: $apk"
        digest="$(sed -n '/^Signer #1 certificate SHA-256 digest: /{s/^Signer #1 certificate SHA-256 digest: //p; q;}' <<<"${output//$'\r'/}")"
        [[ -n "$digest" ]] || die 'Missing signer certificate.'
        if [[ -z "$first" ]]; then first="$digest"; fi
        [[ "$digest" == "$first" ]] || die 'Patched split certificates differ.'
    done
    say "All patched APK signatures verified for device API $sdk with one certificate."
}

# Never enable shell tracing around LSPatch signing.
# LSPatch reads each input APK's signature. Modify the original base manifest,
# then sign the staged split set with a disposable key before LSPatch re-signs it.
# The generated keystore/password are kept under /tmp and removed after patching.
patch_split_set() {
    local -a signing=() staged_inputs=() patch_inputs=()
    local store_password="" alias_password="" alias=""
    local input staged output temporary_signing_dir password_file key_password_file
    local base_count=0
    if [[ -n "${SPOTITHEME_KEYSTORE:-}" ]]; then
        [[ -f "$SPOTITHEME_KEYSTORE" ]] || die 'Custom signing keystore does not exist.'
        alias="${SPOTITHEME_KEY_ALIAS:-}"
        [[ -n "$alias" ]] || die 'Set SPOTITHEME_KEY_ALIAS with SPOTITHEME_KEYSTORE.'
        # Reading interactively avoids storing final signing credentials in the environment.
        [[ "$-" != *x* ]] || die 'Disable shell tracing before custom signing.'
        read -r -s -p 'Keystore password: ' store_password
        printf '\n'
        read -r -s -p 'Key password: ' alias_password
        printf '\n'
        signing=(-k "$SPOTITHEME_KEYSTORE" "$store_password" "$alias" "$alias_password")
    fi
    [[ "$-" != *x* ]] || die 'Disable shell tracing before temporary APK signing.'

    mkdir -p "$WORK/staged" "$WORK/lspatch-input"
    for input in "${INPUT_APKS[@]}"; do
        staged="$WORK/staged/${input##*/}"
        if [[ "${input##*/}" == base.apk ]]; then
            python3 "$INSTALLER/lib/patch_provider_queries.py" "$input" "$staged" || die 'Could not add the narrow SpotiTheme provider visibility query.'
            base_count=$((base_count + 1))
        else
            cp "$input" "$staged"
        fi
        staged_inputs+=("$staged")
    done
    [[ "$base_count" == 1 ]] || die 'Expected exactly one Spotify base APK to stage.'

    temporary_signing_dir="$(mktemp -d "${TMPDIR:-/tmp}/spottheme-lspatch-signing.XXXXXX")"
    password_file="$temporary_signing_dir/keystore-password"
    key_password_file="$temporary_signing_dir/key-password"
    python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > "$password_file"
    cp "$password_file" "$key_password_file"
    chmod 600 "$password_file" "$key_password_file"
    if ! keytool -genkeypair -keystore "$temporary_signing_dir/input.jks" \
            -storepass:file "$password_file" -keypass:file "$password_file" \
            -alias spotitheme-staging -keyalg RSA -keysize 2048 -validity 3650 \
            -dname 'CN=SpotiTheme temporary LSPatch input'; then
        rm -rf "$temporary_signing_dir"
        die 'Could not create a temporary signing key for LSPatch input staging.'
    fi

    for input in "${staged_inputs[@]}"; do
        output="$WORK/lspatch-input/${input##*/}"
        if ! run_apksigner sign --ks "$temporary_signing_dir/input.jks" \
                --ks-key-alias spotitheme-staging --ks-pass "file:$password_file" \
                --key-pass "file:$key_password_file" --out "$output" "$input"; then
            rm -rf "$temporary_signing_dir"
            die "Could not sign staged LSPatch input: ${input##*/}"
        fi
        patch_inputs+=("$output")
    done

    if ! java -jar "$INSTALLER/vendor/lspatch.jar" "${patch_inputs[@]}" -l 2 -m "$MODULE_APK" \
            "${signing[@]}" -o "$WORK/patched"; then
        rm -rf "$temporary_signing_dir"
        die 'LSPatch failed to prepare the split set.'
    fi
    rm -rf "$temporary_signing_dir"
}
