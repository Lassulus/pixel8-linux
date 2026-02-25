{ pkgs, lib, nixos }:

let
  toplevel = nixos.config.system.build.toplevel;

  # Get the closure of the NixOS system
  closureInfo = pkgs.closureInfo { rootPaths = [ toplevel ]; };
in
pkgs.runCommand "pixel8-rootfs.img" {
  nativeBuildInputs = with pkgs; [ e2fsprogs util-linux fakeroot ];
  passthru = { inherit toplevel closureInfo; };
} ''
  # Create a temp dir with the filesystem contents
  root=$(mktemp -d)

  # Copy all store paths
  mkdir -p "$root/nix/store"
  while read path; do
    cp -a "$path" "$root/nix/store/"
  done < ${closureInfo}/store-paths

  # Set up profile symlink
  mkdir -p "$root/nix/var/nix/profiles"
  ln -s "${toplevel}" "$root/nix/var/nix/profiles/system"

  # Create essential directories that will be needed at runtime
  # NixOS init script and activation will populate /etc
  mkdir -p "$root/dev" "$root/proc" "$root/sys" "$root/tmp" "$root/run"
  mkdir -p "$root/var/log" "$root/etc" "$root/root"
  mkdir -p "$root/var/lib/wrappers"

  # Count files and calculate sizes
  fileCount=$(find "$root" | wc -l)
  dirSize=$(du -sb "$root" | cut -f1)

  # 1GB headroom - resize2fs on first boot expands to full partition
  imgSize=$(( dirSize + 1073741824 ))
  # Round up to 4K block alignment (required by fastboot)
  imgSize=$(( (imgSize + 4095) / 4096 * 4096 ))
  inodeCount=$(( fileCount * 150 / 100 ))

  echo "Files: $fileCount, Size: $((dirSize / 1048576))MB, Image: $((imgSize / 1048576))MB, Inodes: $inodeCount"

  # Create the ext4 image using fakeroot so all files appear owned by root:root
  # ext4 (not ext2) required for online resize2fs support
  truncate -s "$imgSize" $out
  fakeroot -- mkfs.ext4 -N "$inodeCount" -d "$root" -L nixos -O ^metadata_csum_seed $out
''
