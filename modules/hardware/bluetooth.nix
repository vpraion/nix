{ pkgs, ... }:

{
  # BlueZ Bluetooth daemon (bluetooth.service) & bluetoothctl CLI.
  hardware.bluetooth = {
    enable      = true;
    powerOnBoot = true;
    settings = {
      General = {
        # Expose device battery percentages over D-Bus (used by Waybar & bluetui).
        Experimental = true;
      };
    };
  };

  # Lightweight terminal UI for managing Bluetooth devices on demand (no tray applet).
  environment.systemPackages = with pkgs; [
    bluetui
  ];
}
