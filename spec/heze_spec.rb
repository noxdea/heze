# frozen_string_literal: true

require "tempfile"
require "fileutils"
require "stringio"
require "okab/zaniah_vector"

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
    expect(quote.text).to eq("│ one two")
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

  # What the preview draws, as text with its position, size, and color.
  def drawn(source, width: 400)
    renderer = Heze::Renderer.new(width: width, height: 400)
    recorder = renderer.send(:vector, Heze::Markdown.parse(source), width, 400)
    recorder.commands.grep(Zaniah::Vector::GlyphRun).map { |run| [run.text, run.glyphs.first[1], run.glyphs.first[2], run.size, run.color] }
      .sort_by { |run| run.values_at(2, 1) }
  end

  it "renders tables with aligned, wrapped, and styled cells" do
    runs = drawn("| Name | Value |\n|---|--:|\n| a \\| b | `1` |\n| #{"word " * 30} | 2 |\n")
    x = runs.to_h { |text, left, *| [text.strip, left] }
    expect(x.fetch("Name")).to eq(x.fetch("a | b"))
    expect(x.fetch("Value")).to be > 300
    expect(x.fetch("1")).to be > x.fetch("Value")
    expect(runs.count { |text, *| text.start_with?("word") }).to be > 1
  end

  it "leaves out heading markers, front matter, and blank rows" do
    runs = drawn("---\nlayout: guide\ntitle: x\n---\n\n## Title\n\ntext\n\n\n\nmore\n\n---\n\nkey: value\n\n---\n")
    expect(runs.map(&:first)).to eq(["Title", "text", "more", "key: value"])
    expect(runs.map { |run| run[3] }.first).to be > runs[1][3]
    expect(runs.map { |run| run[1] }).to all(be >= 16)
    expect(runs[2][2] - runs[1][2]).to be < 40
  end

  it "draws what a quote contains" do
    runs = drawn("> one\n>\n> - two\n>\n> ```\n> three\n> ```\n")
    expect(runs.map(&:first)).to eq(["one", "•", "two", "code", "three"])
  end

  it "draws lists with the blocks they contain and aligned lines" do
    runs = drawn("9. one\n\n   ```\n   code1\n   ```\n10. #{"word " * 40}\n    - inner\n\n- [x] done\n- [ ] open\n")
    x = runs.to_h { |text, left, *| [text.strip, left] }
    expect(runs.map { |run| run[0].strip }).to include("9.", "one", "code1", "10.", "•", "inner", "done", "open")
    expect(runs.map(&:first)).to all(satisfy { |text| !text.match?(/\[[x ]\]/) })
    lines = runs.select { |text, *| text.start_with?("word") }
    expect(lines.length).to be > 1
    expect(lines.map { |run| run[1] }.uniq).to eq([x.fetch("one")])
    expect(x.fetch("inner")).to be > x.fetch("one")
    expect(x.fetch("done")).to eq(x.fetch("open"))
  end

  it "draws only the visible items of a long list" do
    renderer = Heze::Renderer.new(width: 400, height: 400)
    recorder = renderer.send(:vector, Heze::Markdown.parse("- item\n" * 2_000), 400, 400)
    expect(recorder.commands.grep(Zaniah::Vector::GlyphRun).length).to be_between(20, 100)
  end

  it "shows alerts with their title in their own color" do
    title, text = drawn("> [!WARNING]\n> Be careful.\n")
    expect([title[0], text[0]]).to eq(["Warning", "Be careful."])
    expect(title.last).to eq(Zaniah::Color.parse(Zaniah::Theme.dark.colors.warning))
    expect(Heze::Markdown.parse("> [!OTHER]\n> a\n").children.first.text).to eq("│ [!OTHER] a")
  end

  it "numbers footnotes in reading order and puts them at the end" do
    document = Heze::Markdown.parse("a[^b] c[^a] d[^b]\n\n[^a]: first\n[^b]: second[^c]\n[^c]: *third*\n[^d]: unused\n")
    texts = document.children.map(&:text).reject(&:empty?)
    expect(texts).to eq(["a[1] c[3] d[1]", "---", "1. second[2]\n2. third\n3. first"])
  end

  it "links plain addresses without their punctuation" do
    links = ->(source) { Heze::Markdown.parse(source).children.first.runs.filter_map { |text, style| [text, style[:link]] if style[:link] } }
    expect(links.call("See https://a.example/b_(c)?d=1, (www.example.com). http://例え")).to eq([["https://a.example/b_(c)?d=1", "https://a.example/b_(c)?d=1"], ["www.example.com", "http://www.example.com"]])
    expect(links.call("https://a.example。次の文")).to eq([["https://a.example", "https://a.example"]])
    expect(links.call("`https://a.example` [https://b.example](https://c.example) https://d.example/a--b")).to eq([["https://b.example", "https://c.example"]])
  end

  it "reads Markdown inside HTML wrappers" do
    text = ->(source) { Heze::Markdown.parse(source).children.map(&:text).reject { |line| line.strip.empty? } }
    expect(text.call("<details>\n<summary>More</summary>\n\n- **a**\n\n</details>\n\nb\n")).to eq(["More", "• a", "b"])
    expect(text.call("<div align=\"center\">\n\n# Title\n\n</div>\n")).to eq(["# Title"])
    expect(text.call("```\n<details>\n\n</details>\n```\n")).to eq(["<details>\n\n</details>\n"])
    expect(text.call("<div>\n    <b>x</b> y\n</div>\n").map(&:strip)).to eq(["x y"])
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

  it "draws SVG, linked, and sized images, and keeps the text of the others" do
    Dir.mktmpdir do |dir|
      square = '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect width="20" height="10" fill="#f00"/>%s</svg>'
      File.write(File.join(dir, "a.svg"), format(square, ""))
      File.write(File.join(dir, "text.svg"), format(square, "<text>x</text>"))
      File.write(File.join(dir, "broken.png"), "text")
      red = lambda do |source|
        png = Heze::Renderer.new(width: 340, height: 200).render(Heze::Markdown.parse(source), base_path: dir)
        Zaniah::PNG.decode(png).last.unpack("N*").count(0xff0000ff)
      end
      expect(red.call("![a](a.svg)")).to eq(200)
      expect(red.call("[![a](a.svg)](https://example.com)\n![a](a.svg)")).to eq(400)
      expect(red.call("<p align=\"center\">\n  <a href=\"a.svg\"><img src=\"a.svg\" width=\"40\"></a>\n</p>")).to eq(800)
      expect(red.call("<div>\n<img src=\"a.svg\" width=\"10px\">\n</div>")).to eq(50)
      expect(red.call("![a](a.svg) ![t](text.svg) ![b](broken.png) ![m](missing.png)")).to eq(200)
      ["![t](text.svg)", "![b](broken.png)", "See ![a](a.svg)", "[![b](broken.png) ![a](missing.svg)](a.svg)"].each { |source| expect(red.call(source)).to eq(0), source }
      expect(preview("![t](text.svg)", base_path: dir).text).to eq("[image: t]")

      pdf = Heze::Renderer.new(width: 340, height: 200).render_pdf(Heze::Markdown.parse("[![a](a.svg)](https://example.com)"), base_path: dir)
      expect(pdf).to include("/URI (https://example.com)")
    end
  end

  it "links places in the document from its PDF text" do
    source = "[one](#use-it) [two](#use-it-1) [three](#%E6%97%A5%E6%9C%AC-api) [four](#none) [five](#) [six](#own) [seven](#item)\n\n" \
      "# Use *it*!\n\n#{"text\n\n" * 30}## Use it\n\n## 日本 [API](https://example.com)\n\n#{"text\n\n" * 30}## Other\n{: #own}\n\n- <a name=\"item\"></a>last\n"
    pdf = Heze::Renderer.new(theme: Zaniah::Theme.light, width: 500, height: 400).render_pdf(Heze::Markdown.parse(source))
    pages = pdf.scan(%r{^(\d+) 0 obj\s*<< /Type /Page /}).flatten
    links = pdf.scan(%r{/Subtype /Link[^\n]*/Dest \[(\d+) 0 R}).flatten.map { |id| pages.index(id) }
    outline = pdf.scan(%r{/Title [^\n]*?/Dest \[(\d+) 0 R}).flatten.map { |id| pages.index(id) }
    expect(links).to eq([*outline, pages.length - 1])
    expect(links.uniq.length).to be > 1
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
      ["e", {strikethrough: true}], ["f", {link: "g"}], [" (g)", {note: true}], ["https://h.example", {link: "https://h.example"}]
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

  it "exports pages without losing, repeating, or cutting text" do
    code = Array.new(90) { |index| "code#{index} = 1" }.join("\n")
    source = "# First\n\n#{"word " * 40}\n\n```ruby\n#{code}\n```\n\n" + Array.new(12) { |index| "## Part#{index}\n\n#{"text " * 60}\n\n" }.join
    drawn = Hash.new { |hash, page| hash[page] = [] }
    allow_any_instance_of(Okab::Page).to receive(:glyph).and_wrap_original do |original, *args, **options|
      drawn[original.receiver] << [options[:y], options[:unicode]]
      original.call(*args, **options)
    end
    pdf = Heze::Renderer.new(theme: Zaniah::Theme.light, width: 300, height: 400).render_pdf(Heze::Markdown.parse(source))
    expect(pdf).to start_with("%PDF-")
    expect(pdf.scan("/Title").length).to eq(14)
    expect(drawn.length).to be > 5
    expect(drawn.values.flatten(1).map(&:first)).to all(be_between(12, 388))

    text = drawn.values.map { |glyphs| glyphs.group_by(&:first).sort_by { |y, _| -y }.map { |_, line| line.map(&:last).join } }
    lines = text.flatten.join("\n")
    expect(lines.scan(/code\d+/)).to eq(Array.new(90) { |index| "code#{index}" })
    expect(lines.scan(/Part\d+/)).to eq(Array.new(12) { |index| "Part#{index}" })
    expect(lines.scan("text").length).to eq(720)
    expect(text.map(&:last)).to all(satisfy { |line| !line.start_with?("Part") })
  end

  it "makes the links of a PDF page clickable" do
    placed = []
    allow_any_instance_of(Okab::Page).to receive(:link).and_wrap_original do |original, bounds, **options|
      placed << [bounds, options[:uri]]
      original.call(bounds, **options)
    end
    source = "[one](https://a.example) ~~x~~ [local](b.md) <me@example.com>\n\n#{"text\n\n" * 30}[#{"far " * 40}](https://b.example)\n"
    Heze::Renderer.new(theme: Zaniah::Theme.light, width: 300, height: 400).render_pdf(Heze::Markdown.parse(source))
    expect(placed.map(&:last).uniq).to eq(["https://a.example", "mailto:me@example.com", "https://b.example"])
    expect(placed.length).to be > 3
    expect(placed.first.first[1]).to be_between(340, 380)
    expect(placed.map(&:first)).to all(satisfy { |x, y, width, height| x >= 12 && y >= 8 && x + width <= 288 && y + height <= 392 })
  end

  it "exports PDF files by name, with the page size and theme of a print" do
    dir = Dir.mktmpdir("heze-pdf")
    File.write(File.join(dir, "doc.md"), "# Title\n")
    File.write(File.join(dir, "box.svg"), '<svg width="100" height="50"><rect width="100" height="50" fill="#f00"/></svg>')
    sizes = %w[doc.md box.svg].map do |name|
      target = File.join(dir, "#{name}.pdf")
      expect(Heze::CLI.run([File.join(dir, name), "--export", target], out: StringIO.new, err: $stderr)).to eq(0)
      File.binread(target)[/MediaBox \[([^\]]+)\]/, 1].split.map(&:to_f)
    end
    expect(sizes).to eq([[0, 0, 595, 842], [0, 0, 164, 114]])
    expect { Heze::Renderer.new(height: 100).render_pdf(Heze::Markdown.parse("a")) }.to raise_error(Heze::Error, /height/)
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  it "joins source lines and keeps real line breaks" do
    text = ->(source) { Heze::Markdown.parse(source).children.first.text }
    expect(text.call("one\ntwo  \nthree `a\nb`")).to eq("one two\nthree a b")
    expect(text.call("<p>\n  <a href=\"x\">A</a> ·\n  <a href=\"y\">B</a>\n</p>")).to eq("A (x) · B (y)")
    expect(text.call("<pre>\na\n  b\n</pre>")).to eq("a\n  b\n")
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
