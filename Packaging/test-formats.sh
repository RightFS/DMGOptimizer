#!/usr/bin/env bash
set -euo pipefail
cli=${1:?usage: test-formats.sh /absolute/path/to/dmg-optimizer}
root=$(mktemp -d /tmp/dmg-optimizer-formats.XXXXXXXX)
printf 'Test files: %s\n' "$root"
mkdir -p "$root/source/sub"
printf 'DMG Optimizer format fixture\n' > "$root/source/sub/content"
ln -s sub/content "$root/source/link"
/usr/bin/hdiutil create -quiet -srcfolder "$root/source" -fs HFS+ -format UDRO "$root/base.dmg"
/usr/bin/hdiutil convert -quiet "$root/base.dmg" -format UDTO -o "$root/baseline"
for format in UDRO UDRW UDZO UDBZ ULFO ULMO UDTO; do
    if [[ $format == UDRO ]]; then input=$root/base.dmg; else
        /usr/bin/hdiutil convert -quiet "$root/base.dmg" -format "$format" -o "$root/input-$format"
        if [[ $format == UDTO ]]; then input=$root/input-$format.cdr; else input=$root/input-$format.dmg; fi
    fi
    output=$root/output-$format.dmg
    "$cli" "$input" "$output" --jobs 2 --quick
    /usr/bin/hdiutil verify -quiet "$output"
    /usr/bin/hdiutil convert -quiet "$output" -format UDTO -o "$root/raw-$format"
    cmp "$root/baseline.cdr" "$root/raw-$format.cdr"
    printf 'PASS %s: ULMO native verification and identical sectors\n' "$format"
done
"$cli" "$root/base.dmg" "$root/adaptive.dmg" --jobs 2 --adaptive
/usr/bin/hdiutil convert -quiet "$root/adaptive.dmg" -format UDTO -o "$root/raw-adaptive"
cmp "$root/baseline.cdr" "$root/raw-adaptive.cdr"
printf 'PASS adaptive mode\n'
