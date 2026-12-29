{ pkgs, ... }:

{
  # Dual-GPU PCIe Slot Priority & Boot Ordering:
  # The system houses both an AMD Radeon RX 6900 XT (PCIe slot 1, 0000:0d:00.0)
  # and an Nvidia GeForce GTX 1050 Ti (PCIe slot 2, 0000:0e:00.0).
  # - TAG+="boot_vga": Enforces the RX 6900 XT as primary GPU for KMS and Wayland compositors.
  # - TAG+="systemd" + SYMLINK+="dri/primary-gpu": Exposes the primary DRM card as a systemd
  #   device unit so SDDM waits for amdgpu KMS initialization instead of racing against nouveau.
  services.udev.extraRules = ''
    KERNEL=="card*", SUBSYSTEM=="drm", ENV{DEVTYPE}=="drm_minor", KERNELS=="0000:0d:00.0", TAG+="boot_vga", TAG+="systemd", SYMLINK+="dri/primary-gpu"
  '';

  systemd.services.display-manager = {
    wants = [ "dev-dri-primary\\x2dgpu.device" ];
    after = [ "dev-dri-primary\\x2dgpu.device" ];
  };

  programs.corectrl.enable = true;
  users.users.vini.extraGroups = [ "corectrl" ];

  # Expose Gamescope's Vulkan WSI implicit layer system-wide (/run/opengl-driver/share/vulkan/implicit_layer.d)
  # so HDR10 (VK_COLOR_SPACE_HDR10_ST2084_EXT) works on X11/XWayland inside gamescope-session.
  hardware.graphics.extraPackages = with pkgs; [
    gamescope-wsi
  ];
}
