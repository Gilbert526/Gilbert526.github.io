# frozen_string_literal: true

# Runs _scripts/optimize-gallery.ps1 before Jekyll reads the site, so photos
# dropped into ./gallery are turned into web-sized copies automatically.
#
#   ./gallery/<name>.jpg  ->  assets/images/gallery/<slug>.jpg
#                        ->  assets/images/gallery/thumbs/<slug>.jpg
#
# Skipped on non-Windows hosts and when ./gallery is missing (e.g. CI, where the
# folder is gitignored). The script is idempotent: existing outputs are not
# touched, so re-running on every regeneration is cheap.

module GalleryOptimizer
  SCRIPT_PATH = File.join("_scripts", "optimize-gallery.ps1")
  SOURCE_DIR = "gallery"

  @last_signature = nil

  class << self
    def run(site)
      return unless Gem.win_platform?

      gallery = File.join(site.source, SOURCE_DIR)
      return unless File.directory?(gallery)

      script = File.join(site.source, SCRIPT_PATH)
      return unless File.file?(script)

      signature = gallery_signature(gallery)
      return if signature == @last_signature

      shell = find_shell
      return unless shell

      @last_signature = signature
      # Inherit stdio on purpose: capturing output would need pipes, which some
      # confined environments block.
      system(shell, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script)
    end

    private

    # Cheap fingerprint of the folder: newest mtime + file count.
    def gallery_signature(dir)
      files = Dir.glob(File.join(dir, "*")).select { |f| File.file?(f) }
      newest = files.map { |f| File.mtime(f).to_f }.max || 0
      [files.length, newest]
    end

    def find_shell
      %w[pwsh powershell].each do |name|
        exts = ENV["PATHEXT"].to_s.split(";").reject(&:empty?)
        exts = [""] if exts.empty?
        ENV["PATH"].to_s.split(File::PATH_SEPARATOR).each do |dir|
          exts.each do |ext|
            candidate = File.join(dir, "#{name}#{ext}")
            return candidate if File.file?(candidate)
          end
        end
      end
      nil
    end
  end
end

Jekyll::Hooks.register :site, :after_reset do |site|
  GalleryOptimizer.run(site)
end
