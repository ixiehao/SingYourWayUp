# Compatibility for existing local automation. Source before reading current settings.
for legacy_name in $(compgen -v PHRASESING_); do
    current_name="SINGYOURWAYUP_${legacy_name#PHRASESING_}"
    if ! declare -p "$current_name" &>/dev/null; then
        export "$current_name=${!legacy_name}"
    fi
    unset "$legacy_name"
done
unset legacy_name current_name
