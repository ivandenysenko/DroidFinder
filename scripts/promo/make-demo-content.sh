#!/bin/zsh
# Builds the demo phones (~/Library/Caches/DroidFinderDemo) used by `DroidFinder --demo` (debug build).
set -e
ROOT=~/Library/Caches/DroidFinderDemo
HERE=${0:A:h}
rm -rf $ROOT && mkdir -p $ROOT
swift $HERE/make-demo-content.swift $ROOT
ff() { ffmpeg -hide_banner -loglevel error -y "$@"; }
cam=$ROOT/phone1/DCIM/Camera
names=(PXL_20261114_163012.mp4 PXL_20261121_071544.mp4 PXL_20261206_190233.mp4)
for i in 0 1 2; do
  out=$cam/${names[$((i+1))]}
  ff -loop 1 -i $ROOT/video-src-$i.jpg -t 7 -vf "scale=3840:-1,zoompan=z='1+0.0015*on':x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':d=1:s=1920x1440:fps=30,format=yuv420p" -c:v libx264 -b:v 30M $out
  cp $ROOT/video-src-$i.jpg $ROOT/thumbs/${names[$((i+1))]}.jpg
  touch -t 2026111${i}1830 $out
done
ff -loop 1 -i $ROOT/video-src-1.jpg -t 10 -vf "scale=3840:-1,zoompan=z='1.2-0.0006*on':d=1:s=1920x1440:fps=30,format=yuv420p" -c:v libx264 -b:v 40M "$ROOT/phone1/Movies/Mountain timelapse.mp4"
cp $ROOT/video-src-1.jpg "$ROOT/thumbs/Mountain timelapse.mp4.jpg"
i=0
for n in "Morning Run" "Focus Beats" "Rainy Evening" "Road Trip Mix"; do
  ff -f lavfi -i "sine=frequency=$((220+i*110)):duration=20" -c:a aac -b:a 192k "$ROOT/phone1/Music/$n.m4a"; i=$((i+1))
done
ff -f lavfi -i "sine=frequency=330:duration=30" -c:a aac "$ROOT/phone1/Recordings/Voice note 12.m4a"
ff -f lavfi -i "sine=frequency=440:duration=60" -c:a aac -b:a 128k "$ROOT/phone1/Podcasts/Episode 12 – Slow Travel.m4a"
rm -f $ROOT/video-src-*.jpg
du -sh $ROOT/phone1 $ROOT/phone2
