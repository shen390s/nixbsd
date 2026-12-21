# Edit this configuration file to define what should be installed on
# your system. Help is available in the NixBSD documentation.
{ config, lib, pkgs, ... }:

{
  imports =
    [ # Include the results of the hardware scan.
      ./hardware-configuration.nix
    ];

  # Use the FreeBSD stand boot loader.
  boot.loader.stand-freebsd.enable = true;

  networking.hostName = "nixbsd"; # Define your hostname.

  # Set your time zone.
  time.timeZone = "America/New_York";

  nix.settings = {
     experimental-features =  ["nix-command" "flakes"];
     trusted-users = ["rshen"];
  };

  # Define a user account. Don't forget to set a password with 'passwd'.
  users.users.rshen = {
    isNormalUser = true;
    extraGroups = [ "wheel" ]; # Enable 'sudo' for the user.
  };

  # List packages installed in system profile.
  environment.systemPackages = with pkgs; [
     vim
     git
  ];

  # Enable the OpenSSH daemon.
  services.sshd.enable = true;

  # This option defines the first version of NixBSD installed on this
  # particular machine, and is used to maintain compatibility with
  # application data (e.g. databases) created on older versions.
  # Most users should NEVER change this value after the initial install.
  system.stateVersion = "26.11";
}
