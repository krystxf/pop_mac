# The Homebrew cask for Pop Mac. The release workflow fills in the version and
# the checksum, and copies the result to Casks/pop-mac.rb in krystxf/homebrew-tap.
cask "pop-mac" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/krystxf/pop_mac/releases/download/v#{version}/PopMac.zip"
  name "Pop Mac"
  desc "Pop!_OS Shell tiling window manager"
  homepage "https://github.com/krystxf/pop_mac"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :ventura

  app "PopMac.app"

  uninstall quit: "dev.krystof.popmac"

  zap trash: "~/.config/pop-mac"

  caveats <<~EOS
    Pop Mac needs Accessibility access. macOS asks for it on the first start:
      System Settings > Privacy & Security > Accessibility
    On macOS 27.3 and later, the list is named System & App Protection Override.
  EOS
end
