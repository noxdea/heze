# frozen_string_literal: true

require "tempfile"
require "fileutils"
require "stringio"

RSpec.describe Heze do
  it "maps Markdown headings and paragraphs" do
    document = Heze::Markdown.parse("# Title\n\nHello **world**")
    expect(document.children.map(&:type)).to include(:header, :p)
    expect(document.children.first.text).to eq("# Title")
  end

  it "parses fenced code blocks in GFM mode" do
    document = Heze::Markdown.parse("```ruby\nputs 1\n```")
    expect(document.children.first.type).to eq(:codeblock)
    expect(document.children.first.text).to include("puts 1")
    expect(Heze::Highlight.tokens(document.children.first)).not_to be_empty
  end

  it "keeps list, quote, and table structure visible in preview text" do
    document = Heze::Markdown.parse("- one\n- two\n\n> quote\n\n| a | b |\n|---|---|\n| c | d |")
    text = document.children.map(&:text).join("\n")
    expect(text).to include("• one", "│ quote", "c | d")
  end

  it "maps entities, typography, task markers, and HTML to readable text" do
    document = Heze::Markdown.parse("It's a \"quote\" &amp; more -- yes...\n\n- [x] done\n- [ ] todo\n\na<br>b<!-- hidden --><img alt=\"pic\" src=\"x\">\n")
    paragraph, list, html = document.children.reject { |node| node.type == :blank }
    expect(paragraph.text).to eq("It’s a “quote” & more – yes…")
    expect(list.text).to eq("• [x] done\n• [ ] todo")
    expect(html.text).to eq("a\nb[image: pic]")
  end

  it "keeps nested list indentation and ordered list numbers" do
    document = Heze::Markdown.parse("3. a\n4. b\n   - c\n\n> one\n> two\n")
    list, quote = document.children.reject { |node| node.type == :blank }
    expect(list.text).to eq("3. a\n4. b\n   • c")
    expect(quote.text).to eq("│ one\n│ two")
  end

  it "maps deeply nested lists without repeating the work at each level" do
    calls = 0
    allow(Heze::Node).to receive(:new).and_wrap_original { |original, **options| calls += 1; original.call(**options) }
    Heze::Markdown.parse(12.times.map { |depth| "#{"  " * depth}- item\n" }.join)
    expect(calls).to be < 100
  end

  def preview(source, base_path: nil)
    renderer = Heze::Renderer.new(width: 320, height: 240)
    document = Heze::Markdown.parse(source)
    app = Zaniah::App.new
    window = app.open_window(backend: :headless, width: 320, height: 240)
    app.global(:theme, Zaniah::Theme.dark)
    node = document.children.first
    element = renderer.send(:render_node, node, base_path: base_path)
    window.draw { element }
    window.tick
    element
  ensure
    window&.close
  end

  it "sizes headings by level" do
    heights = ["# a", "## a", "### a", "#### a"].map do |source|
      Zaniah::PNG.decode(Heze::Renderer.new(width: 80, height: 60).render(Heze::Markdown.parse(source)))
        .last.unpack("L*").each_slice(80).count { |row| row.uniq.length > 1 }
    end
    expect(heights).to eq(heights.sort.reverse)
    expect(heights.uniq.length).to be > 1
  end

  it "renders tables, including cells that contain the text separator" do
    table = preview("| Name | Value |\n|---|---|\n| a \\| b | 1 |\n")
    expect(table).to be_a(Zaniah::UI::Table)
    expect(table.tui_cells).to eq("Name | Value\na | b | 1")
  end

  it "draws local images and keeps the text of images it cannot open" do
    dir = Dir.mktmpdir("heze-images")
    File.binwrite(File.join(dir, "dot.png"), Zaniah::PNG.encode(2, 1, "\xff\x00\x00\xff".b * 2))
    png = Heze::Renderer.new(width: 80, height: 60).render(Heze::Markdown.parse("![dot](dot.png)"), base_path: dir)
    expect(Zaniah::PNG.decode(png).last.unpack("N*").count(0xff0000ff)).to eq(2)
    expect(preview("![dot](missing.png)", base_path: dir).text).to eq("[image: dot]")
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  it "reports unusable arguments without a backtrace" do
    dir = Dir.mktmpdir("heze-cli")
    path = File.join(dir, "doc.md")
    File.write(path, "# title\n")
    [[], [path, "--width", "0", "--export", File.join(dir, "x.png")], [path, "--export", File.join(dir, "missing", "x.png")]].each do |argv|
      err = StringIO.new
      expect(Heze::CLI.run(argv, out: StringIO.new, err: err)).to eq(1)
      expect(err.string).to start_with("heze: ")
    end
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  def wait_until
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
    sleep 0.05 until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    expect(yield).to be_truthy
  end

  it "refreshes a watched SVG export" do
    dir = Dir.mktmpdir("heze-svg")
    path, png = File.join(dir, "mark.svg"), File.join(dir, "mark.png")
    svg = '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8" fill="%s"/></svg>'
    File.write(path, format(svg, "#ff0000"))
    out, err = StringIO.new, StringIO.new
    thread = Thread.new { Heze::CLI.run([path, "--watch", "--width", "80", "--height", "80", "--export", png], out: out, err: err) }
    shows = ->(color) { File.file?(png) && File.size?(png) && Zaniah::PNG.decode(File.binread(png)).last.unpack("N*").include?(color) rescue false }
    wait_until { shows.call(0xff0000ff) }
    File.write(path, format(svg, "#00ff00"))
    offset = 0
    wait_until do
      File.utime(Time.now, Time.now + (offset += 5), path)
      shows.call(0x00ff00ff)
    end
    expect(err.string).to eq("")
  ensure
    thread&.kill&.join
    FileUtils.remove_entry(dir) if dir
  end

  it "returns after the preview window closes" do
    dir = Dir.mktmpdir("heze-close")
    path = File.join(dir, "doc.md")
    File.write(path, "# title\n")
    out = StringIO.new
    allow(out).to receive(:tty?).and_return(true)
    allow_any_instance_of(Heze::Renderer).to receive(:show)
    thread = Thread.new { Heze::CLI.run([path], out: out, err: StringIO.new) }
    expect(thread.join(10)&.value).to eq(0)
  ensure
    thread&.kill&.join
    FileUtils.remove_entry(dir) if dir
  end

  it "rejects unsupported SVG features, including those found while drawing" do
    dir = Dir.mktmpdir("heze-svg")
    path = File.join(dir, "icon.svg")
    ['<filter id="blur"/>', "<text>a</text>", '<rect width="8" height="8" fill="url(#none)"/>'].each do |body|
      File.write(path, %(<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8">#{body}</svg>))
      expect { Heze::SVG.parse(path) }.to raise_error(Heze::Error, /SVG/)
    end
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  it "draws the SVG gradients that Zaniah supports" do
    skip "this Zaniah has no SVG gradients" unless Zaniah::SVG::ELEMENTS.include?("linearGradient")
    dir = Dir.mktmpdir("heze-svg")
    path = File.join(dir, "icon.svg")
    File.write(path, <<~SVG)
      <svg xmlns="http://www.w3.org/2000/svg" width="32" height="8">
        <defs><linearGradient id="g"><stop offset="0" stop-color="#ff0000"/><stop offset="1" stop-color="#0000ff"/></linearGradient></defs>
        <rect width="32" height="8" fill="url(#g)"/>
      </svg>
    SVG
    png = Heze::Renderer.new(width: 96, height: 72).render(Heze::SVG.parse(path))
    expect(Zaniah::PNG.decode(png).last.unpack("N*").uniq.length).to be > 16
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  it "reports a font failure instead of drawing a preview without text" do
    allow(Zaniah::TextSystem::FontDB).to receive(:new).and_raise(Zaniah::Error, "no fonts")
    expect { Heze::Renderer.new }.to raise_error(Zaniah::Error, "no fonts")
  end

  it "keeps inline styles beside the readable text" do
    paragraph = Heze::Markdown.parse("a **b *c*** `d` ~~e~~ [f](g) <https://h.example>\n").children.first
    expect(paragraph.text).to eq("a b c d e f (g) https://h.example")
    expect(paragraph.runs.reject { |text, _| text == " " }).to eq([
      ["a ", {}], ["b ", {bold: true}], ["c", {bold: true, italic: true}], ["d", {code: true}],
      ["e", {strikethrough: true}], ["f", {link: true}], [" (g)", {note: true}], ["https://h.example", {link: true}]
    ])
    list = Heze::Markdown.parse("- **a**\n  - `b`\n").children.first
    expect(list.runs.select { |_, style| style.any? }).to eq([["a", {bold: true}], ["b", {code: true}]])
  end

  it "draws inline code and links in their own colors" do
    skip "this Zaniah cannot wrap styled text" unless Zaniah::UI::RichText.const_defined?(:STYLE_KEYS)
    colors = ->(source) { Zaniah::PNG.decode(Heze::Renderer.new(width: 160, height: 60).render(Heze::Markdown.parse(source))).last.unpack("N*").uniq }
    plain = colors.call("code")
    expect(colors.call("`code`") - plain).not_to be_empty
    expect(colors.call("[code](x)") - plain).not_to be_empty
  end

  it "exports the whole document at the height it needs" do
    renderer = Heze::Renderer.new(width: 200, height: 60)
    size = ->(source, **options) { Zaniah::PNG.decode(renderer.render(Heze::Markdown.parse(source), **options)).first(2) }
    long = "word " * 200 + "\n\n" + "- item\n" * 30
    expect(size.call(long)).to eq([200, 60])
    width, height = size.call(long, full: true)
    expect([width, height]).to match([200, be > 700])
    expect(size.call("a", full: true).last).to be < 60
    stub_const("Heze::Renderer::PIXEL_LIMIT", 200 * (height - 1))
    expect { size.call(long, full: true) }.to raise_error(Heze::Error, /limit is #{height - 1}/)
  end

  it "tolerates a deleted watched file" do
    dir = Dir.mktmpdir("heze-watch")
    path = File.join(dir, "doc.md")
    File.write(path, "# title\n")
    watcher = Heze::Watcher.new(path)
    File.unlink(path)
    expect { watcher.poll }.not_to raise_error
    expect(watcher.error).to be_a(Heze::Error)
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  it "rejects unknown preview backends" do
    dir = Dir.mktmpdir("heze-backend")
    path = File.join(dir, "doc.md")
    File.write(path, "# title\n")
    err = StringIO.new
    expect(Heze::CLI.run([path, "--backend", "nonsense"], out: StringIO.new, err: err)).to eq(1)
    expect(err.string).to include("unknown backend")
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  it "renders structured Markdown as a deterministic PNG" do
    document = Heze::Markdown.parse("# Title\n\n```ruby\nputs 1\n```\n\n> quote")
    first = Heze::Renderer.new(width: 320, height: 240).render(document)
    second = Heze::Renderer.new(width: 320, height: 240).render(document)
    expect(first.byteslice(0, 8)).to eq("\x89PNG\r\n\x1a\n".b)
    expect(second).to eq(first)
  end

  it "resolves Markdown images relative to the source file" do
    dir = Dir.mktmpdir("heze-images")
    FileUtils.mkdir_p(File.join(dir, "assets"))
    File.binwrite(File.join(dir, "assets", "dot.png"), Zaniah::PNG.encode(1, 1, "\xff\x00\x00\xff".b))
    path = File.join(dir, "doc.md")
    File.write(path, "![dot](assets/dot.png)\n")
    document = Heze::Markdown.parse(Heze::Source.read(path))
    expect(Heze::Renderer.new(width: 160, height: 120).render(document, base_path: dir)).to start_with("\x89PNG".b)
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  it "decodes Japanese Windows-31J Markdown" do
    dir = Dir.mktmpdir("heze-encoding")
    path = File.join(dir, "doc.md")
    File.binwrite(path, "# 日本語の見出し\n".encode("Windows-31J"))
    expect(Heze::Source.read(path)).to include("日本語の見出し")
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  it "strips a UTF-8 BOM before parsing Markdown" do
    expect(Heze::Markdown.parse("\uFEFF# title\n").children.first.text).to eq("# title")
  end
end
