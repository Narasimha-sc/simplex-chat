#!/bin/bash
# usage: vm/run-vm.sh <iso url> <payload dir with msi/simplex.msi and peer/simplex-chat.exe> <minutes>
set -eu
ISO_URL=$1
PAYLOAD=$2
MINUTES=$3
SRC=$PWD/vm
OUT=$PWD/evidence
mkdir -p $OUT/host-shots

W=/mnt/vm
[ -d /mnt ] || W=$RUNNER_TEMP/vm
sudo mkdir -p $W
sudo chown $(id -u):$(id -g) $W

grep -m1 'model name' /proc/cpuinfo | tee $OUT/host-cpu.txt
sudo chmod 666 /dev/kvm
qemu-system-x86_64 -audiodev help | tee $OUT/qemu-audio-backends.txt
grep -qx pa $OUT/qemu-audio-backends.txt

export XDG_RUNTIME_DIR=$W/xdg
mkdir -p $XDG_RUNTIME_DIR
chmod 700 $XDG_RUNTIME_DIR
pulseaudio --daemonize=yes --exit-idle-time=-1 --log-target=file:$OUT/pulseaudio.log
pactl load-module module-null-sink sink_name=mic > /dev/null
pactl load-module module-null-sink sink_name=spk > /dev/null
pactl list short sinks | tee $OUT/pulseaudio-devices.txt
pactl list short sources | tee -a $OUT/pulseaudio-devices.txt
ffmpeg -v error -f lavfi -i "sine=frequency=440:duration=60" -af volume=4 -ac 2 -ar 48000 $W/mic.wav
( while :; do paplay --device=mic $W/mic.wav || sleep 1; done ) &
MIC=$!
sleep 2
timeout 4 parecord --device=mic.monitor --rate=16000 --channels=1 --format=s16le --file-format=wav $W/mic-check.wav || true
python3 $SRC/analyze.py file $W/mic-check.wav | tee $OUT/host-microphone-check.txt
grep -q 'whole file: .*440 Hz tone' $OUT/host-microphone-check.txt

curl -fsSL -o $W/win.iso "$ISO_URL"
ls -l $W/win.iso
sudo mkdir -p /mnt/iso
sudo mount -o loop,ro $W/win.iso /mnt/iso
WIM=$(ls /mnt/iso/sources/install.wim /mnt/iso/sources/install.esd 2>/dev/null | head -1)
wiminfo "$WIM" > $OUT/wiminfo.txt
INDEX=$(python3 - $OUT/wiminfo.txt ENTERPRISE <<'EOF'
import re, sys
blocks = re.split(r'\n(?=Index:)', open(sys.argv[1]).read())
edition = sys.argv[2]
best = None
for b in blocks:
    f = dict(re.findall(r'^([A-Za-z ]+):\s*(.*)$', b, re.M))
    if 'Index' not in f:
        continue
    name = f.get('Name', '').upper()
    if edition in name or edition in f.get('Edition ID', '').upper():
        best = f['Index']
print(best or '')
EOF
)
echo "image index: $INDEX"
grep -A3 "^Index:  *$INDEX\$" $OUT/wiminfo.txt || true
test -n "$INDEX"
sudo umount /mnt/iso

mkdir -p $W/unattend
sed -e "s/__IMAGE_INDEX__/$INDEX/" -e "s/__SYSTEM_LOCALE__/en-US/" $SRC/autounattend-client.xml > $W/unattend/autounattend.xml
xorriso -as mkisofs -quiet -J -r -V UNATTEND -o $W/unattend.iso $W/unattend

truncate -s 3G $W/data.img
echo 'type=0c' | sfdisk -q $W/data.img
LOOP=$(sudo losetup -P -f --show $W/data.img)
sudo mkfs.vfat -F 32 -n SXDATA ${LOOP}p1 > /dev/null
sudo mkdir -p /mnt/data
sudo mount -o uid=$(id -u),gid=$(id -g) ${LOOP}p1 /mnt/data
python3 -c "import sys; open('/mnt/data/run.cmd','w',newline='\r\n').write(open(sys.argv[1]).read())" $SRC/run.cmd
cp $SRC/voice.ps1 $SRC/tone880.m4a /mnt/data/
cp -r $PAYLOAD/msi $PAYLOAD/peer /mnt/data/
find /mnt/data -type f -exec ls -l {} +
sudo umount /mnt/data
sudo losetup -d $LOOP

parecord --device=spk.monitor --rate=16000 --channels=1 --format=s16le --raw $W/spk.raw &
SPK=$!
SPK_START=$(date +%s)

qemu-img create -q -f qcow2 $W/disk.qcow2 60G
qemu-system-x86_64 -enable-kvm -machine pc -cpu host -smp 4 -m 6144 -rtc base=utc \
  -drive file=$W/disk.qcow2,if=ide,index=0,media=disk \
  -drive file=$W/win.iso,if=ide,index=1,media=cdrom,readonly=on \
  -drive file=$W/unattend.iso,if=ide,index=2,media=cdrom,readonly=on \
  -drive file=$W/data.img,if=none,id=data,format=raw \
  -device usb-ehci,id=ehci -device usb-storage,bus=ehci.0,drive=data \
  -audiodev pa,id=snd,out.name=spk,in.name=mic.monitor \
  -device intel-hda -device hda-duplex,audiodev=snd \
  -nic user,model=e1000 \
  -boot order=dc -vga std -display none \
  -monitor unix:$W/mon.sock,server,nowait > $OUT/qemu.log 2>&1 &
QEMU=$!

n=0
end=$(( $(date +%s) + MINUTES * 60 ))
while kill -0 $QEMU 2>/dev/null && [ $(date +%s) -lt $end ]; do
  sleep 60
  n=$((n + 1))
  echo "screendump $OUT/host-shots/$(printf %03d $n).png -f png" | socat - UNIX-CONNECT:$W/mon.sock > /dev/null 2>&1 || true
  echo "$(date -u +%H:%M:%S) VM running, screenshot $n"
done
if kill -0 $QEMU 2>/dev/null; then
  echo "VM still running after $MINUTES minutes: stopping it"
  echo "quit" | socat - UNIX-CONNECT:$W/mon.sock || true
  sleep 5
fi
wait $QEMU || true
cat $OUT/qemu.log
kill -INT $SPK || true
wait $SPK || true
kill $MIC || true
pactl list short sink-inputs || true

LOOP=$(sudo losetup -P -f --show $W/data.img)
sudo mount -o ro ${LOOP}p1 /mnt/data
cp -r /mnt/data/results $OUT/guest 2>/dev/null || echo "no guest results"
cp /mnt/data/results-console.txt $OUT/ 2>/dev/null || true
sudo umount /mnt/data
sudo losetup -d $LOOP

python3 $SRC/analyze.py capture $W/spk.raw $SPK_START | tee $OUT/host-speaker-capture.txt
ffmpeg -v error -f s16le -ar 16000 -ac 1 -i $W/spk.raw -b:a 24k $OUT/host-speaker-capture.mp3 || true
if [ -f $OUT/guest/voice-from-app.m4a ]; then
  ffprobe -v error -show_entries format=duration,bit_rate:stream=codec_name,sample_rate,channels -of default=nw=1 $OUT/guest/voice-from-app.m4a | tee $OUT/voice-from-app.txt
  python3 $SRC/analyze.py file $OUT/guest/voice-from-app.m4a | tee -a $OUT/voice-from-app.txt
else
  echo "no voice file from the app" | tee $OUT/voice-from-app.txt
fi
test -f $OUT/guest/checks.txt && cat $OUT/guest/checks.txt
