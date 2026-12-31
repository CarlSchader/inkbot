{
  pkgs ? import <nixpkgs> { },
}:

let
  kernel = pkgs.linux;
  modulesDir = "${kernel.modules}/lib/modules/${kernel.modDirVersion}";

  pureMockGuest = pkgs.stdenv.mkDerivation {
    pname = "pure-mock-guest";
    version = "0.1.0";
    src = ./guest;
    buildInputs = [ pkgs.zlib ];
    buildPhase = ''
      $CC -O2 -Wall -Wextra -Werror -o pure-mock-guest pure_mock_guest.c -lz
    '';
    installPhase = ''
      mkdir -p $out/bin
      cp pure-mock-guest $out/bin/
    '';
  };

  pureRmemudBridge = pkgs.stdenv.mkDerivation {
    pname = "pure-rmemud-bridge";
    version = "0.1.0";
    src = ./guest;
    buildPhase = ''
      $CC -O2 -Wall -Wextra -Werror -o pure-rmemud-bridge pure_rmemud_bridge.c
    '';
    installPhase = ''
      mkdir -p $out/bin
      cp pure-rmemud-bridge $out/bin/
    '';
  };

  qemuAarch64Static = pkgs.pkgsStatic.qemu-user;

  initrd =
    pkgs.runCommand "pure-kvm-initrd.cpio.gz"
      {
        nativeBuildInputs = [
          pkgs.cpio
          pkgs.glibc.bin
          pkgs.gzip
          pkgs.patchelf
          pkgs.xz
        ];
      }
      ''
        root=$TMPDIR/initrd
        mkdir -p "$root"/{bin,sbin,lib,lib64,lib/modules,proc,sys,dev,run,tmp,etc,mnt}
        mkdir -p "$root"/opt/rmemu/root/sys/{class/hwmon/hwmon0,class/input,class/power_supply,devices/platform/lpgpr,devices/platform/suspend-event,devices/soc0,firmware/devicetree/base/display-info,nfc/info,nfc/status,power}

        # Copy busybox, pure-mock-guest, pure-rmemud-bridge, and static qemu-aarch64
        cp ${pkgs.busybox}/bin/busybox "$root/bin/busybox"
        cp ${pureMockGuest}/bin/pure-mock-guest "$root/bin/pure-mock-guest"
        cp ${pureRmemudBridge}/bin/pure-rmemud-bridge "$root/bin/pure-rmemud-bridge"
        cp ${qemuAarch64Static}/bin/qemu-aarch64 "$root/bin/qemu-aarch64"
        chmod 0755 "$root/bin/busybox" "$root/bin/pure-mock-guest" "$root/bin/pure-rmemud-bridge" "$root/bin/qemu-aarch64"

        copy_libs() {
          bin="$1"
          ldd "$bin" | awk '/=> \// {print $3} /^\t\// {print $1}' | while read -r lib; do
            [ -e "$lib" ] || continue
            base=$(basename "$lib")
            case "$base" in
              ld-linux-*.so*)
                cp -L "$lib" "$root/lib64/$base"
                chmod 0755 "$root/lib64/$base"
                ;;
              *)
                cp -L "$lib" "$root/lib/$base"
                chmod 0755 "$root/lib/$base"
                ;;
            esac
          done
        }

        copy_libs "$root/bin/busybox"
        copy_libs "$root/bin/pure-mock-guest"
        copy_libs "$root/bin/pure-rmemud-bridge"

        loader=$(basename "$root"/lib64/ld-linux-*.so*)
        patchelf --set-interpreter "/lib64/$loader" --set-rpath /lib "$root/bin/busybox"
        patchelf --set-interpreter "/lib64/$loader" --set-rpath /lib "$root/bin/pure-mock-guest"
        patchelf --set-interpreter "/lib64/$loader" --set-rpath /lib "$root/bin/pure-rmemud-bridge"

        # Install busybox applets needed by /init (mock + Tatsu mode)
        for applet in sh mount umount mkdir cp ln ls cat basename dirname tr seq sleep kill killall sync poweroff insmod ip ifconfig echo chroot chmod rm mv hostname grep head tail dd md5sum cut ps awk sed touch mknod; do
          ln -sf busybox "$root/bin/$applet"
        done

        # Decompress exact required kernel modules for fast insmod in guest init
        for rel in \
          kernel/drivers/virtio/virtio.ko.xz \
          kernel/drivers/virtio/virtio_ring.ko.xz \
          kernel/drivers/virtio/virtio_pci_legacy_dev.ko.xz \
          kernel/drivers/virtio/virtio_pci_modern_dev.ko.xz \
          kernel/drivers/virtio/virtio_pci.ko.xz \
          kernel/drivers/char/virtio_console.ko.xz \
          kernel/drivers/block/virtio_blk.ko.xz \
          kernel/lib/crc/crc16.ko.xz \
          kernel/crypto/crc32c-cryptoapi.ko.xz \
          kernel/fs/mbcache.ko.xz \
          kernel/fs/jbd2/jbd2.ko.xz \
          kernel/fs/ext4/ext4.ko.xz \
          kernel/drivers/acpi/tiny-power-button.ko.xz \
          kernel/fs/overlayfs/overlay.ko.xz; do
          src="${modulesDir}/$rel"
          dst="$root/lib/modules/$(basename "$rel" .xz)"
          xz -dc "$src" > "$dst"
        done

        # Synthetic Paper Pure (Tatsu) fake hardware tree for mock mode (metadata only)
        S="$root/opt/rmemu/root/sys"
        printf 'reMarkable Tatsu\n' > "$S/devices/soc0/machine"
        printf '00000000000000000000000000000000\n' > "$S/devices/soc0/serial_number"
        printf 'reMarkable Tatsu\0' > "$S/firmware/devicetree/base/model"
        printf 'rm,tatsu\0' > "$S/firmware/devicetree/base/compatible"
        printf '\x00\x00\x05\x7c' > "$S/firmware/devicetree/base/display-info/display-width"
        printf '\x00\x00\x07\x50' > "$S/firmware/devicetree/base/display-info/display-height"
        printf '\x00\x00\x00\xe2' > "$S/firmware/devicetree/base/display-info/display-dpi"
        printf '\x00\x00\x00\x18' > "$S/firmware/devicetree/base/display-info/display-bpp"

        printf 'ertj0eg103fa\n' > "$S/class/hwmon/hwmon0/name"
        printf '25000\n' > "$S/class/hwmon/hwmon0/temp1_input"

        mkdir -p "$S/class/power_supply"/{max77818_battery,max77818-charger,max77963-charger,nfc-marker-battery,elants-marker-battery}
        printf '85\n' > "$S/class/power_supply/max77818_battery/capacity"
        printf 'Discharging\n' > "$S/class/power_supply/max77818_battery/status"
        printf '1\n' > "$S/class/power_supply/max77818_battery/present"
        printf 'Battery\n' > "$S/class/power_supply/max77818_battery/type"
        printf '0\n' > "$S/class/power_supply/max77818-charger/online"
        printf 'Not charging\n' > "$S/class/power_supply/max77818-charger/status"
        printf 'USB\n' > "$S/class/power_supply/max77818-charger/type"
        printf '0\n' > "$S/class/power_supply/max77963-charger/online"
        printf 'Not charging\n' > "$S/class/power_supply/max77963-charger/status"
        printf '82\n' > "$S/class/power_supply/nfc-marker-battery/capacity"
        printf '0\n' > "$S/class/power_supply/nfc-marker-battery/online"
        printf '0\n' > "$S/class/power_supply/nfc-marker-battery/present"
        printf 'Discharging\n' > "$S/class/power_supply/nfc-marker-battery/status"
        printf '82\n' > "$S/class/power_supply/elants-marker-battery/capacity"

        printf 'DEVICE_UNDOCKED\n' > "$S/nfc/status/device_state"
        printf 'RM0000EMU0001\n' > "$S/nfc/info/marker_uid"
        printf 'a\n' > "$S/devices/platform/lpgpr/root_part"
        printf '1\n' > "$S/devices/platform/lpgpr/roota_errcnt"
        printf '0\n' > "$S/devices/platform/lpgpr/rootb_errcnt"
        printf 'mem\n' > "$S/power/state"

        mkdir -p "$S/class/input"/{event0/device,event1/device,event2/device,event3/device}
        printf '44440000.bbnsm:pwrkey\n' > "$S/class/input/event0/device/name"
        printf 'Elan marker input\n' > "$S/class/input/event1/device/name"
        printf 'Elan touchscreen\n' > "$S/class/input/event2/device/name"
        printf 'gpio-hall-sensors\n' > "$S/class/input/event3/device/name"

        cp ${./guest/init.sh} "$root/init"
        chmod 0755 "$root/init"

        (cd "$root" && find . -print0 | sort -z | cpio --null -o --format=newc --owner=0:0 --quiet | gzip -n -6 > "$out")
      '';

  manifest = pkgs.writeText "pure-kvm-manifest.json" (
    builtins.toJSON {
      qemu_bin = "${pkgs.qemu_test}/bin/qemu-system-x86_64";
      kernel_bzimage = "${kernel}/bzImage";
      kernel_version = kernel.modDirVersion;
      initrd = "${initrd}";
      python3 = "${pkgs.python3}/bin/python3";
      qemu_user_aarch64 = "${qemuAarch64Static}/bin/qemu-aarch64";
    }
  );
in
pkgs.runCommand "inkbot-pure-kvm-harness" { } ''
  mkdir -p $out/share/pure-kvm
  ln -s ${manifest} $out/share/pure-kvm/manifest.json
  ln -s ${initrd} $out/share/pure-kvm/initrd.cpio.gz
  ln -s ${kernel}/bzImage $out/share/pure-kvm/bzImage
  ln -s ${pureMockGuest}/bin/pure-mock-guest $out/share/pure-kvm/pure-mock-guest
  ln -s ${pureRmemudBridge}/bin/pure-rmemud-bridge $out/share/pure-kvm/pure-rmemud-bridge
''
