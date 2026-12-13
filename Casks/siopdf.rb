cask "siopdf" do
  version "1.3.1"
  sha256 "228899cbd51d84cc4b493342a4ec9c7506e0305f4c15f67fed8bc0a0cf340c34"

  url "https://github.com/Kur0sio/SioPDF/releases/download/v#{version}/SioPDF.#{version}.Installer.dmg"
  name "SioPDF"
  desc "Read, edit, and annotate PDF documents"
  homepage "https://github.com/Kur0sio/SioPDF"

  depends_on macos: :ventura

  app "SioPDF.app"
end
