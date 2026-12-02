#!/bin/zsh
# Gather the game data into android/build/GameData (not in git) and push it to
# the phone's app folder (/sdcard/Android/data/<package>/files) with adb.
# Only changed files are sent, so re-running is quick.
#   ./make-gamedata.sh [songs-folder]   default songs: ../../sm-rio/Songs
set -euo pipefail
HERE=${0:A:h}
ENGINE=${HERE:h}
SONGS_SRC=${1:-$ENGINE/../sm-rio/Songs}
OUT=$HERE/build/GameData
PKG=io.github.raveitoutofficial.raveitout
DEST=/sdcard/Android/data/$PKG/files
source "$HERE/env.sh"
mkdir -p "$OUT"

sync() { rsync -a --delete --exclude '.DS_Store' "$@"; }
for d in Announcers BGAnimations BackgroundEffects BackgroundTransitions Characters Courses Data Scripts; do
  [[ -d $ENGINE/$d ]] && sync "$ENGINE/$d/" "$OUT/$d/"
done
mkdir -p "$OUT/Themes" "$OUT/NoteSkins" "$OUT/Songs" "$OUT/Save"
sync "$ENGINE/Themes/_fallback/" "$OUT/Themes/_fallback/"
sync "$ENGINE/Themes/RaveItOut/" "$OUT/Themes/RaveItOut/"
sync "$ENGINE/NoteSkins/common/" "$OUT/NoteSkins/common/"
sync "$ENGINE/NoteSkins/pump/" "$OUT/NoteSkins/pump/"
# A small set of songs to start with; more can be copied over USB later.
for g in "03-Rave It Out Miami Nights" "99-Easy"; do
  [[ -d $SONGS_SRC/$g ]] && sync "$SONGS_SRC/$g/" "$OUT/Songs/$g/"
done

# First-launch preferences (only pushed if the phone has none yet).
cat > "$HERE/build/SeedPreferences.ini" <<'INI'
[Options]
CurrentGame=pump
Theme=RaveItOut
VideoRenderers=gles3
ShowLoadingWindow=0
Windowed=0
ShowStats=1
LogToDisk=1
ShowLogOutput=1

[Game-pump]
Announcer=
DefaultModifiers=m300,rio,30% mini
Theme=RaveItOut
INI
du -sh "$OUT"

adb shell mkdir -p "$DEST/Save"
adb push --sync "$OUT/." "$DEST/" | tail -1
if ! adb shell "[ -f $DEST/Save/Preferences.ini ]"; then
  adb push "$HERE/build/SeedPreferences.ini" "$DEST/Save/Preferences.ini" | tail -1
fi
