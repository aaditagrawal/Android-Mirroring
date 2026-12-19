cask "android-mirroring" do
  version "1.1.0"
  sha256 "60016c3827c153b2356208478ead3aa6c377367f15f3f2ce8975ae4ebb9c6933"

  url "https://github.com/aaditagrawal/Android-Mirroring/releases/download/v#{version}/Android-Mirroring-#{version}-arm64.dmg"
  name "Android Mirroring"
  desc "Native Android screen mirroring and agent control"
  homepage "https://github.com/aaditagrawal/Android-Mirroring"

  depends_on arch: :arm64
  depends_on cask: "android-platform-tools"
  depends_on macos: :sonoma

  app "Android Mirroring.app"
  binary "#{appdir}/Android Mirroring.app/Contents/MacOS/droidctl", target: "droidctl"
end
