#!/bin/zsh
# Restart the demo app with clean view settings. Arg: initial phone count.
pkill -f "Debug/DroidFinder.app/Contents/MacOS/DroidFinder" ; sleep 1
D=com.vidyatek.DroidFinder
defaults write $D sortAscending -bool YES; defaults write $D sortKey name; defaults write $D viewMode list
defaults write $D sidebarFolders -array "DCIM/Camera" "Download" "Pictures" "Movies" "Documents" "Music"
open -n ~/Projects/DroidFinder/build/dd/Build/Products/Debug/DroidFinder.app --args --demo
sleep 4
P=${0:A:h}
$P/democtl phones ${1:-1}; sleep 1; $P/democtl layout 1
