#!/bin/bash
# usage: vm/run-vm.sh <iso url> <system locale> <config.json> <msi dir> <minutes>
set -eu
ISO_URL=$1
LOCALE=$2
CONFIG=$3
MSI_DIR=$4
MINUTES=$5
SRC=$PWD/vm
OUT=$PWD/evidence
mkdir -p $OUT/host-shots

W=/mnt/vm
[ -d /mnt ] || W=$RUNNER_TEMP/vm
sudo mkdir -p $W
sudo chown $(id -u):$(id -g) $W

grep -m1 'model name' /proc/cpuinfo | tee $OUT/host-cpu.txt
grep -m1 flags /proc/cpuinfo | tr ' ' '\n' | grep -E '^avx512(f|bw|vl)$' | tr '\n' ' ' | tee -a $OUT/host-cpu.txt
echo | tee -a $OUT/host-cpu.txt
sudo chmod 666 /dev/kvm
ls -l /dev/kvm

curl -fsSL -o $W/win.iso "$ISO_URL"
ls -l $W/win.iso
sudo mkdir -p /mnt/iso
sudo mount -o loop,ro $W/win.iso /mnt/iso
WIM=$(ls /mnt/iso/sources/install.wim /mnt/iso/sources/install.esd 2>/dev/null | head -1)
wiminfo "$WIM" > $OUT/wiminfo.txt
INDEX=$(python3 - $OUT/wiminfo.txt "${EDITION:-DATACENTER}" <<'EOF'
import re, sys
blocks = re.split(r'\n(?=Index:)', open(sys.argv[1]).read())
edition = sys.argv[2]
best = None
for b in blocks:
    f = dict(re.findall(r'^([A-Za-z ]+):\s*(.*)$', b, re.M))
    if 'Index' not in f:
        continue
    name = f.get('Name', '').upper()
    matches = edition in name or edition in f.get('Edition ID', '').upper()
    core = 'CORE' in name or f.get('Installation Type', '').strip() == 'Server Core'
    if matches and not core:
        best = f['Index']
print(best or '')
EOF
)
echo "image index: $INDEX"
grep -A3 "^Index:  *$INDEX\$" $OUT/wiminfo.txt || true
test -n "$INDEX"
sudo umount /mnt/iso

mkdir -p $W/unattend
sed -e "s/__IMAGE_INDEX__/$INDEX/" -e "s/__SYSTEM_LOCALE__/$LOCALE/" $SRC/${TEMPLATE:-autounattend.xml} > $W/unattend/autounattend.xml
xorriso -as mkisofs -quiet -J -r -V UNATTEND -o $W/unattend.iso $W/unattend

truncate -s 3G $W/data.img
echo 'type=0c' | sfdisk -q $W/data.img
LOOP=$(sudo losetup -P -f --show $W/data.img)
sudo mkfs.vfat -F 32 -n SXDATA ${LOOP}p1 > /dev/null
sudo mkdir -p /mnt/data
sudo mount -o uid=$(id -u),gid=$(id -g) ${LOOP}p1 /mnt/data
python3 -c "import sys; open('/mnt/data/run.cmd','w',newline='\r\n').write(open(sys.argv[1]).read())" $SRC/run.cmd
cp $SRC/test.ps1 /mnt/data/test.ps1
cp $CONFIG /mnt/data/config.json
mkdir -p /mnt/data/msi
cp $MSI_DIR/*.msi /mnt/data/msi/
ls -la /mnt/data /mnt/data/msi
sudo umount /mnt/data
sudo losetup -d $LOOP

qemu-img create -q -f qcow2 $W/disk.qcow2 60G
qemu-system-x86_64 -enable-kvm -machine pc -cpu host -smp 4 -m 6144 -rtc base=utc \
  -drive file=$W/disk.qcow2,if=ide,index=0,media=disk \
  -drive file=$W/win.iso,if=ide,index=1,media=cdrom,readonly=on \
  -drive file=$W/unattend.iso,if=ide,index=2,media=cdrom,readonly=on \
  -drive file=$W/data.img,if=none,id=data,format=raw \
  -device usb-ehci,id=ehci -device usb-storage,bus=ehci.0,drive=data \
  -boot order=dc -nic none -vga std -display none \
  -monitor unix:$W/mon.sock,server,nowait > $OUT/qemu.log 2>&1 &
QEMU=$!

n=0
end=$(( $(date +%s) + MINUTES * 60 ))
while kill -0 $QEMU 2>/dev/null && [ $(date +%s) -lt $end ]; do
  sleep 120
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

LOOP=$(sudo losetup -P -f --show $W/data.img)
sudo mount -o ro ${LOOP}p1 /mnt/data
cp -r /mnt/data/results $OUT/guest 2>/dev/null || echo "no guest results"
cp /mnt/data/results-console.txt $OUT/ 2>/dev/null || true
sudo umount /mnt/data
sudo losetup -d $LOOP
test -f $OUT/guest/checks.txt && cat $OUT/guest/checks.txt
