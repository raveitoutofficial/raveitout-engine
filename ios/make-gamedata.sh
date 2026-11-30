#!/bin/zsh
# Gather the game data the iPad app ships with into ios/build/GameData
# (not in git). The Xcode project copies that folder into the app.
#   ./make-gamedata.sh [songs-folder]   default songs: ../../sm-rio/Songs
set -euo pipefail

HERE=${0:A:h}
ENGINE=${HERE:h}                      # sm-rio-ios worktree
SONGS_SRC=${1:-$ENGINE/../sm-rio/Songs}
OUT=$HERE/build/GameData
mkdir -p "$OUT"

sync() { rsync -a --delete --exclude '.DS_Store' "$@"; }

for d in Announcers BGAnimations BackgroundEffects BackgroundTransitions Characters Courses Data Scripts; do
  [[ -d $ENGINE/$d ]] && sync "$ENGINE/$d/" "$OUT/$d/"
done
mkdir -p "$OUT/Themes" "$OUT/NoteSkins" "$OUT/Songs"
sync "$ENGINE/Themes/_fallback/" "$OUT/Themes/_fallback/"
sync "$ENGINE/Themes/RaveItOut/" "$OUT/Themes/RaveItOut/"
sync "$ENGINE/NoteSkins/common/" "$OUT/NoteSkins/common/"
sync "$ENGINE/NoteSkins/pump/" "$OUT/NoteSkins/pump/"

# A small set of songs for the proof of concept. More can be added later
# through the Files app (On My iPad > Rave It Out > Songs).
for g in "03-Rave It Out Miami Nights" "99-Easy"; do
  [[ -d $SONGS_SRC/$g ]] && sync "$SONGS_SRC/$g/" "$OUT/Songs/$g/"
done

# First-launch preferences: Rave It Out theme, pump, Metal, full screen.
# Offset -0.028 s was measured on the iPad Pro M5 speaker with the in-game sync tool.
cat > "$OUT/SeedPreferences.ini" <<'EOF'
[Options]
CurrentGame=pump
Theme=RaveItOut
VideoRenderers=metal
LastSeenVideoDriver=OpenGL
ShowLoadingWindow=0
Windowed=0
MSAASamples=4
ShowStats=1
GlobalOffsetSeconds=-0.028

[Game-pump]
Announcer=
DefaultModifiers=m300,rio-3d,30% mini
Theme=RaveItOut
EOF

du -sh "$OUT"
