# frozen_string_literal: true

# Execute the real generated render and publication code on a deterministic
# worker/main/Metal fixture. No native GPU or libmpv measurement is implied.
def verify_generated_frame_publication(swiftc:, texture:, protocol:, safe:, video:, ring:, work:)
  replacements = {
    'RENDER' => texture[/^  private var anime4kFrameGeneration:.*?(?=^  static private func getProcAddress)/m],
    'PROTOCOL' => protocol[/^public protocol ResizableTextureProtocol:.*\z/m],
    'SAFE' => safe[/^public class SafeResizableTexture:.*\z/m],
    'UPDATE' => video[/^  private func _updateCallback\(forceAnime4kRedraw:.*?(?=^[ \t]+private func videoSize)/m],
    'RING' => ring.sub("import CoreVideo\n", '')
  }
  fixture = File.read(File.join(__dir__, 'fixtures', 'frame_publication_glue.swift'))
  replacements.each do |name, source|
    raise "missing generated frame-publication #{name}" unless source
    fixture = fixture.sub("// INSERT_#{name}") { source }
  end

  src = File.join(work, 'FramePublicationWitness.swift')
  bin = File.join(work, 'frame-publication-witness')
  File.write(src, fixture)
  abort 'could not compile generated frame-publication witness' unless system(swiftc, '-parse-as-library', src, '-o', bin)
  abort 'generated frame-publication witness failed' unless system(bin)
end
