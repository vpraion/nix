# =============================================================================
# AMDGPU Hang Debugging Specialisation (UMR + amdgpu.gpu_recovery=0)
#
# Adds a separate "gpu-debug" entry to systemd-boot while leaving the default
# boot entry completely untouched. Boot into "gpu-debug" only when capturing a
# GPU hang; a normal reboot returns to standard GPU recovery automatically.
#
# To remove completely once debugging is finished, comment out this module in
# configuration.nix and run `nixos-rebuild switch`.
# =============================================================================

{ pkgs, ... }:

let
  # Primary RX 6900 XT PCI address (see ./gpu.nix).
  amdGpuPci = "0000:0d:00.0";

  # One-shot helper intended to be run over SSH while the GPU is frozen.
  # Captures UMR waves, ring streams, kernel logs, and GPU configuration into
  # ~/gpu-hang-dumps/hang-<timestamp>/ plus a ready-to-upload .tar.gz archive.
  gpuHangDump = pkgs.writeShellApplication {
    name = "gpu-hang-dump";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      gnugrep
      gnutar
      gzip
      systemd
      umr
    ];
    runtimeEnv = {
      AMD_GPU_PCI = amdGpuPci;
    };
    text = ''
      if [[ "$EUID" -ne 0 ]]; then
        echo "Error: gpu-hang-dump must be run as root (for UMR/debugfs access)." >&2
        echo "Usage: sudo gpu-hang-dump [ring_name]" >&2
        exit 1
      fi

      RING="''${1:-gfx_0.0.0}"
      TIMESTAMP="$(date +%Y%m%d-%H%M%S)"

      TARGET_USER="''${SUDO_USER:-root}"
      TARGET_HOME="$(awk -F: -v u="$TARGET_USER" '$1 == u { print $6 }' /etc/passwd)"
      TARGET_HOME="''${TARGET_HOME:-/root}"

      BASE_DIR="$TARGET_HOME/gpu-hang-dumps"
      OUT_DIR="$BASE_DIR/hang-$TIMESTAMP"
      ARCHIVE="$BASE_DIR/hang-$TIMESTAMP.tar.gz"
      mkdir -p "$OUT_DIR"

      echo "==> Saving GPU hang dump for $AMD_GPU_PCI to: $OUT_DIR"

      if ! grep -q 'amdgpu\.gpu_recovery=0' /proc/cmdline; then
        echo "WARNING: amdgpu.gpu_recovery=0 is NOT set in /proc/cmdline." >&2
        echo "         Did you boot into the 'gpu-debug' systemd-boot entry?" >&2
      fi

      # 1. System & kernel metadata
      {
        echo "Timestamp: $(date -Is)"
        echo "Target PCI: $AMD_GPU_PCI"
        echo "Primary Ring: $RING"
        echo ""
        echo "=== uname -a ==="
        uname -a
        echo ""
        echo "=== /proc/cmdline ==="
        cat /proc/cmdline
      } > "$OUT_DIR/system_info.txt"

      # 2. Kernel log (captures page fault signature & timed-out ring name)
      echo "==> Capturing kernel journal (dmesg)..."
      journalctl -b 0 -k --no-pager > "$OUT_DIR/dmesg.log" 2>&1 || true

      # Auto-detect any additional timed-out rings reported by amdgpu in dmesg
      RINGS=("$RING")
      while IFS= read -r detected_ring; do
        if [[ -n "$detected_ring" && "$detected_ring" != "$RING" ]]; then
          RINGS+=("$detected_ring")
        fi
      done < <(grep -oE 'ring [a-zA-Z0-9_.]+ timeout' "$OUT_DIR/dmesg.log" | awk '{print $2}' | sort -u || true)

      # 3. UMR hardware configuration summary
      echo "==> Capturing UMR GPU config..."
      if ! timeout 30s umr --by-pci "$AMD_GPU_PCI" -c > "$OUT_DIR/umr_config.log" 2>&1; then
        echo "WARNING: umr -c exited with an error or timed out (see umr_config.log)" >&2
      fi

      # 4. UMR active waves & ring streams (per Mesa RADV hang debugging docs)
      for r in "''${RINGS[@]}"; do
        echo "==> Dumping UMR waves for ring: $r ..."
        if ! timeout 60s umr --by-pci "$AMD_GPU_PCI" -O bits,halt_waves -go 0 -wa "$r" -go 1 \
          > "$OUT_DIR/umr_waves_''${r}.log" 2>&1; then
          echo "WARNING: umr waves dump for $r exited with an error or timed out" >&2
        fi

        echo "==> Dumping UMR ring stream for ring: $r ..."
        if ! timeout 60s umr --by-pci "$AMD_GPU_PCI" -RS "$r" \
          > "$OUT_DIR/umr_ring_''${r}.log" 2>&1; then
          echo "WARNING: umr ring dump for $r exited with an error or timed out" >&2
        fi
      done

      # 5. AMDGPU fence info from debugfs (safe read-only status)
      for fence_file in /sys/kernel/debug/dri/*/amdgpu_fence_info; do
        if [[ -r "$fence_file" ]]; then
          card_id="$(basename "$(dirname "$fence_file")")"
          cat "$fence_file" > "$OUT_DIR/amdgpu_fence_info_''${card_id}.log" 2>&1 || true
        fi
      done

      # 6. Copy devcoredump if the kernel happened to generate one
      for coredump in /sys/class/drm/card*/device/devcoredump/data; do
        if [[ -r "$coredump" ]]; then
          card_name="$(basename "$(dirname "$(dirname "$coredump")")")"
          echo "==> Copying AMDGPU devcoredump ($card_name)..."
          cat "$coredump" > "$OUT_DIR/devcoredump_''${card_name}.bin" 2>/dev/null || true
        fi
      done

      # 7. Package archive & fix ownership for easy scp/upload
      tar -czf "$ARCHIVE" -C "$BASE_DIR" "hang-$TIMESTAMP"
      if [[ "$TARGET_USER" != "root" ]]; then
        chown -R "$TARGET_USER:" "$BASE_DIR"
      fi

      # Flush to disk in case a hard reboot is required
      sync

      echo ""
      echo "==> Done! Files saved to:"
      echo "    Directory: $OUT_DIR"
      echo "    Archive:   $ARCHIVE"
      ls -lh "$OUT_DIR"
      echo ""
      echo "You can now safely reboot with: sudo reboot"
    '';
  };
in
{
  specialisation.gpu-debug.configuration = {
    # Clearly label the systemd-boot entry and /etc/os-release.
    system.nixos.tags = [ "gpu-debug" ];

    # Disable automatic AMDGPU reset so faulting shader waves & ring state stay
    # frozen in place for live UMR inspection over SSH.
    boot.kernelParams = [
      "amdgpu.gpu_recovery=0"
    ];

    # Install AMD's UMR debugger and the one-command SSH hang dump helper.
    environment.systemPackages = [
      pkgs.umr
      gpuHangDump
    ];
  };
}
