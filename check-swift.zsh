#!/bin/zsh
set -eu
cd "${0:A:h}"
out="$(mktemp -d "${TMPDIR:-/tmp}/linkgo-check.XXXXXXXX")"
mkdir -p "$out"
cd 'LinkGo Voice'
for source in ../Tests/*.swift; do
    name=$(basename "$source" .swift)
    case "$name" in
    RegistrationChecks) base=(Services/RegistrationHistory.swift) ;;
    TransferChecks|DialPlanChecks) base=(Services/DialPlanProcessor.swift) ;;
    *) base=(Models/SipModels.swift Services/AccountQrCodec.swift Services/CallAvailability.swift Services/CallOwnership.swift Services/DialPlanProcessor.swift Services/AccountStorage.swift Services/RegistrationHistory.swift) ;;
    esac
    for mode in release debug; do
        flags=()
        if [[ "$mode" = debug ]]; then flags+=(-D DEBUG); fi
        /usr/bin/xcrun swiftc -module-cache-path "$out/ModuleCache" -parse-as-library "${flags[@]}" "${base[@]}" "$source" -o "$out/$name-$mode"
        "$out/$name-$mode"
    done
done
