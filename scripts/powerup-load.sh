#!/bin/sh
# PowerUp fixed persistence: patched mt_7615e + PowerUpVHT80=4, once per boot.
LOG=/tmp/powerup.log
[ -e /tmp/powerup-tried ] && exit 0
touch /tmp/powerup-tried
echo "$(date): powerup load start" >> $LOG
i=0
while [ $i -lt 60 ]; do
  [ -e /sys/class/net/ra0 ] && break
  sleep 1; i=$((i+1))
done
sleep 5
gzip -dc /etc/storage/powerup/mt_7615e-orig-patched.ko.gz > /tmp/mt_7615e-orig-patched.ko 2>>$LOG
MD5=$(/usr/bin/md5sum /tmp/mt_7615e-orig-patched.ko | awk '{print $1}')
echo "$(date): ko md5 $MD5" >> $LOG
[ "$MD5" = "4a6057cacabf60bfab88e6659b1b1875" ] || { echo "md5 mismatch, abort" >> $LOG; exit 1; }
for f in /etc/Wireless/iNIC/iNIC_ap.dat /etc/Wireless/RT2860/RT2860AP.dat; do
  grep -q "^PowerUpVHT80=" "$f" || echo "PowerUpVHT80=4:4:4:4:4:4:4" >> "$f"
done
/sbin/ifconfig ra0 down 2>/dev/null
/sbin/ifconfig rax0 down 2>/dev/null
/sbin/ifconfig ra1 down 2>/dev/null
/sbin/ifconfig rax1 down 2>/dev/null
sleep 1
/sbin/rmmod mt_7615e 2>>$LOG
sleep 1
/sbin/insmod /tmp/mt_7615e-orig-patched.ko 2>>$LOG || { echo "insmod failed" >> $LOG; exit 1; }
sleep 2
/sbin/ifconfig ra0 up
/sbin/ifconfig rax0 up
/usr/sbin/brctl addif br0 ra0 2>/dev/null
/usr/sbin/brctl addif br0 rax0 2>/dev/null
echo "$(date): powerup load done" >> $LOG
