let
  # the same pin as mod/shell.nix, so every repo builds with one zig
  nixpkgs = fetchTarball {
    url = "https://github.com/NixOS/nixpkgs/archive/13e53762c5afaf384d4614e94527a9ccfafe41d0.tar.gz";
    sha256 = "sha256-pgG/CO+txdf2sA2z6DsM+2G3F9ajfIp/3BMC4wfKMDY=";
  };
  pkgs = import nixpkgs { };
in
pkgs.mkShell {
  packages = with pkgs; [ zig_0_17 bun unzip ];
}
