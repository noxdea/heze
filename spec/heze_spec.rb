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

  it "maps each kind of HTML and Markdown to a style" do
    runs = ->(source) { Heze::Markdown.parse(source).children.first.runs }
    { "b" => { bold: true }, "strong" => { bold: true }, "i" => { italic: true }, "em" => { italic: true }, "s" => { strikethrough: true },
      "del" => { strikethrough: true }, "kbd" => { code: true }, "samp" => { code: true }, "span" => {}, "strike" => { strikethrough: true }, "font" => {} }.each do |tag, style|
      expect(runs.call("a <#{tag}>x</#{tag}>")).to eq([["a ", {}], ["x", style]]), tag
    end
    expect(Heze::Markdown.parse("<p>a <s>x</s> <picture><source><img alt=\"y\"></picture> z</p>").children.first.text).to eq("a x [image: y] z")
    expect(runs.call("a[^1]\n\n[^1]: b")).to eq([["a", {}], ["[1]", { note: true }]])
    expect(runs.call("<pre>\n<b>a</b>\n  <i>b</i>\n</pre>")).to eq([["a\n  b\n", { code: true }]])
    expect(runs.call("    a\n")).to eq([["a\n", { code: true }]])
    expect(runs.call("### a")).to eq([["### ", {}], ["a", {}]])
    expect(runs.call("0. a\n1. b")).to eq([["1. ", {}], ["a", {}], ["\n", {}], ["2. ", {}], ["b", {}]])
  end

  it "keeps what a node says besides its text" do
    attributes = ->(source) { Heze::Markdown.parse(source).children.first.attributes }
    expect(attributes.call("```ruby\nx\n```")).to include("language" => "ruby")
    expect(attributes.call("```\nx\n```")).not_to have_key("language")
    expect(attributes.call("4. a")).to include("start" => 4)
    expect(attributes.call("0. a")).to include("start" => 1)
    expect(attributes.call("- a")).not_to have_key("start")
    expect(attributes.call("|a|b|\n|:-:|--:|\n|c|d|")).to include("alignment" => %i[center right])
    expect(attributes.call("### a")).to include("level" => 3)
  end

  it "ends an address where the reader would" do
    links = ->(source) { Heze::Markdown.parse(source).children.first.runs.filter_map { |text, style| text if style[:link] } }
    { "https://a.example/b_(c)" => ["https://a.example/b_(c)"], "(https://a.example/b)" => ["https://a.example/b"], "https://a.example/(b))." => ["https://a.example/(b)"],
      "https://a.example text *b*" => ["https://a.example"], "https://a.example\"b\"" => ["https://a.example"], "https://a.example  \nb" => ["https://a.example"],
      "x https://a.example/a*b*" => [], "*b* https://a.example" => ["https://a.example"] }.each { |source, expected| expect(links.call(source)).to eq(expected), source }
  end

  it "reads UTF-8 files without Menkar, and Chinese files as Chinese" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "doc.md")
      chinese = "这是一个中文文档，用来说明如何使用这个程序。请先阅读说明，然后再开始安装。\n" * 3
      File.binwrite(path, chinese.encode(Encoding::GBK))
      expect(Heze::Source.read(path)).to eq(chinese)
      File.binwrite(path, "\x00\x01\x02\xFF".b * 20)
      expect { Heze::Source.read(path) }.to raise_error(Heze::Error, "binary input: #{path}")

      hide_const("Menkar")
      File.binwrite(path, "\uFEFF日本\n")
      expect(Heze::Source.read(path)).to eq("日本\n")
      File.binwrite(path, "\xFF\xFEa".b)
      expect { Heze::Source.read(path) }.to raise_error(Heze::Error, "invalid UTF-8 input: #{path}")
      expect { Heze::Source.read("#{path}x") }.to raise_error(Heze::Error, "file not found: #{path}x")
    end
  end

  it "finds themes by object, file, and name" do
    expect(Heze::Theme.resolve(Zaniah::Theme.light)).to eq(Zaniah::Theme.light)
    expect { Heze::Theme.resolve("missing") }.to raise_error(Heze::Error, "unknown theme: missing")
    builtin = Heze::Theme.resolve(:light)
    hide_const("Auva")
    expect(Heze::Theme.resolve(:light)).to eq(Zaniah::Theme.light)
    stub_const("Auva", Module.new { def self.load(path) = [:file, path]; def self.builtin(name) = [:name, name] })
    expect([Heze::Theme.resolve(__FILE__), Heze::Theme.resolve(:light)]).to eq([[:file, __FILE__], %i[name light]])
    expect(builtin).to respond_to(:colors)
  end

  # The colors of the runs by the names that the theme gives them.
  def colors(source)
    names = %i[text info success warning danger accent text_muted].to_h { |name| [Zaniah::Color.parse(Zaniah::Theme.dark.colors.public_send(name)), name] }
    drawn(source).to_h { |text, *, color| [text.strip, names.fetch(color)] }.except("")
  end

  it "draws each style and each kind of code token in its color" do
    allow(Zaniah::TextSystem::FontDB).to receive(:new).and_wrap_original { |original, **| original.call(paths: []) }
    expect(colors("a **b** *i* ***e*** `c` [l](x) ~~s~~ n[^1]\n\n[^1]: f")).to include(
      "a" => :text, "b" => :info, "i" => :info, "e" => :info, "c" => :warning, "l" => :info, "(x)" => :text_muted, "s" => :text_muted, "[1]" => :text_muted
    )
    expect(colors("```ruby\ndef a = \"x\" + 1 # c\n```")).to eq("ruby" => :text_muted, "def" => :info, "a =" => :text, "\"x\"" => :success, "+" => :text, "1" => :warning, "# c" => :text_muted)
    expect(colors("```unknown\ndef a\n```")).to eq("unknown" => :text_muted, "def a" => :text)
    expect(colors("> [!CAUTION]\n> a")).to eq("Caution" => :danger, "a" => :text)
    expect(Heze::Highlight.tokens(Heze::Markdown.parse("a").children.first)).to eq([])
  end

  it "draws bold and italic text with installed faces of the same family" do
    plain, bold, italic = Array.new(3) { Zaniah::TextSystem::FontDB.new(paths: []).find }
    allow(Zaniah::TextSystem::FontDB).to receive(:new).and_wrap_original do |original, **options|
      original.call(paths: []).tap do |db|
        allow(db).to receive(:find) { |weight: 400, style: :normal, **| style == :italic ? italic : { 400 => plain, 700 => bold }.fetch(weight) } unless options.key?(:paths)
      end
    end
    recording = Heze::Renderer.new(width: 400, height: 100).send(:vector, Heze::Markdown.parse("a **b** *i* `c`"), 400, 100)
    fonts = recording.commands.grep(Zaniah::Vector::GlyphRun).to_h { |run| [run.text.strip, run.font] }
    expect([fonts["b"], fonts["i"]]).to match([be(bold), be(italic)])
    expect([plain, bold, italic]).not_to include(be(fonts["a"]), be(fonts["c"]))
    expect(colors("a **b** *i*")).to eq("a" => :text, "b" => :text, "i" => :text)
  end

  def commands(source, type)
    Heze::Renderer.new(width: 400, height: 400).send(:vector, Heze::Markdown.parse(source), 400, 400).commands.grep(type)
  end

  it "draws boxes, bars, and lines around the text" do
    color = ->(name) { Zaniah::Color.parse(Zaniah::Theme.dark.colors.public_send(name)) }
    done, open = commands("- [x] a\n- [ ] b\n", Zaniah::Vector::Quad).select { |quad| quad.radii.first.positive? }
    expect([done.fill, done.border.last]).to eq([color.call(:accent)] * 2)
    expect([open.fill.a, open.border.last]).to eq([0.0, color.call(:text_muted)])
    expect(done.bounds.width).to eq(done.bounds.height).and be_between(8, 14)

    rows = commands("|a|b|\n|-|-|\n|c|d|\n|e|f|\n", Zaniah::Vector::Quad).select { |quad| quad.border.last == color.call(:border) }.drop(1)
    expect(rows.map { |quad| quad.border.first }).to eq([[0, 0, 1, 0], [0, 0, 1, 0], [0, 0, 0, 0]])
    expect(rows.map { |quad| quad.fill == color.call(:surface) }).to eq([true, false, false])

    { "> a" => :accent, "> [!TIP]\n> a" => :success }.each do |source, name|
      bar = commands(source, Zaniah::Vector::Quad).find { |quad| quad.border.first.last.positive? }
      expect([bar.border.first.first(3), bar.border.last]).to eq([[0, 0, 0], color.call(name)])
    end
    text, struck, link = drawn("a ~~s~~ [l](x)").map { |run| run[1] }.values_at(0, 1, 3)
    lines = commands("a ~~s~~ [l](x)", Zaniah::Vector::Underline)
    expect(lines.map(&:x)).to eq([struck, link])
    expect(lines.first.y).to be < lines.last.y
    expect(text).to be < struck
  end

  it "numbers the items of a list and puts their texts in line" do
    runs = drawn("8. a\n9. b\n10. c\n11. d\n")
    expect(runs.map(&:first)).to eq(["8.", "a", "9.", "b", "10.", "c", "11.", "d"])
    markers, texts = runs.partition { |run| run[0].end_with?(".") }.map { |part| part.map { |run| run[1] }.uniq }
    expect([markers.length, texts.length]).to eq([1, 1])
    expect(drawn("100. a").last[1]).to be > drawn("1. a").last[1]
    gaps = drawn("- a\n- b\n\nc\n\nd").reject { |run| run[0] == "•" }.map { |run| run[2] }.each_cons(2).map { |upper, lower| lower - upper }
    expect(gaps[0]).to be < gaps[1]
    expect(gaps[1]).to be_within(0.1).of(gaps[2])
    expect(drawn("a\n\n## b").last[2] - drawn("a\n\nb").last[2]).to be > 10
  end

  # Runs the preview in a window without a screen. The block takes the place of its event loop.
  def show(document, **options, &steps)
    opened = nil
    allow_any_instance_of(Zaniah::App).to receive(:open_window).and_wrap_original do |original, **window_options|
      opened ||= window_options
      original.call(**window_options, backend: :headless).tap { |window| window.define_singleton_method(:run) { steps.call(window) } }
    end
    Heze::Renderer.new(width: 500, height: 200).show(document, **options)
    opened
  end

  def pixels(window)
    window.tick
    window.device.pixels.dup
  end

  it "opens the preview with the backend of the platform" do
    { "arm64-darwin25" => :mac, "x64-mingw-ucrt" => :windows, "x86_64-linux" => :linux }.each do |platform, backend|
      renderer = Heze::Renderer.new(width: 500, height: 200)
      allow(Heze::Renderer).to receive(:new).and_return(renderer)
      stub_const("RUBY_PLATFORM", platform)
      opened = show(Heze::Markdown.parse("a"), title: "Doc") { |window| expect(window).not_to be_closed }
      expect(opened).to eq(backend: backend, width: 500, height: 200, title: "Doc")
    end
    expect(show(Heze::Markdown.parse("a"), backend: :tui) {}).to include(backend: :tui, title: "Heze")
  end

  it "shows a changed document at the same place, and why it cannot be read" do
    long = (1..60).map { |number| "text #{number}\n\n" }.join
    source = "# One\n\n#{long}"
    watcher = Struct.new(:news, :error) { def poll = news.tap { self.news = false } }.new(false)
    result = -> { Heze::Markdown.parse(source) }
    show(result.call, watcher: watcher, loader: -> { result.call }) do |window|
      top = pixels(window)
      expect(top).to eq(Zaniah::PNG.decode(Heze::Renderer.new(width: 500, height: 200).render(result.call)).last)
      window.input(Zaniah::Input::ScrollWheel.new(position: Zaniah::Point.new(100, 100), delta: Zaniah::Point.new(0, 200), phase: nil, modifiers: []))
      begin window.tick end while window.animation_active?
      window.request_frame
      scrolled = pixels(window)
      expect(scrolled).not_to eq(top)
      window.request_frame
      expect(pixels(window)).to eq(scrolled)

      source = "# Two\n\n#{long}"
      expect(pixels(window)).to eq(scrolled)
      watcher.news = true
      expect(pixels(window)).to eq(scrolled)
      source = "# Two\n\n#{long.gsub("text", "more")}"
      watcher.news = true
      changed = pixels(window)
      expect(changed).not_to eq(scrolled)

      result = -> { raise Heze::Error, "broken" }
      watcher.news = true
      failed = pixels(window)
      expect(failed).not_to eq(changed)
      watcher.news, watcher.error = true, Heze::Error.new("file not found")
      missing = pixels(window)
      expect([failed, changed]).not_to include(missing)
      result = -> { Heze::Markdown.parse(source) }
      watcher.news, watcher.error = true, nil
      expect(pixels(window)).to eq(changed)
    end
  end

  it "lists the files of a directory and shows the one that is clicked" do
    Dir.mktmpdir do |dir|
      paths = %w[a.md b.md c.md].map { |name| File.join(dir, name) }
      paths.first(2).each { |path| File.write(path, "# In #{File.basename(path)}\n\n![dot](dot.png)\n") }
      File.binwrite(File.join(dir, "dot.png"), Zaniah::PNG.encode(20, 20, "\xff\x00\x00\xff".b * 400))
      first, second = paths.first(2).map do |path|
        image = nil
        show(Heze.load(path), files: paths, selected_path: path) { |window| image = pixels(window) }
        image
      end
      expect(first).not_to eq(second)
      expect(first.unpack("N*").count(0xff0000ff)).to be >= 380

      watcher = Heze::Watcher.new(paths[0])
      show(Heze.load(paths[0]), files: paths, selected_path: paths[0], loader: Heze.method(:load), watcher: watcher) do |window|
        expect(pixels(window)).to eq(first)
        buttons = window.accessibility_tree.root.children.flat_map(&:children)
        expect(buttons.map(&:label)).to eq(%w[a.md b.md c.md])
        click = lambda do |index|
          area = buttons[index].bounds
          point = Zaniah::Point.new(area.x + 5, area.y + 5)
          window.input(Zaniah::Input::MouseDown.new(position: point, button: :left, modifiers: [], click_count: 1))
          window.input(Zaniah::Input::MouseUp.new(position: point, button: :left, modifiers: []))
          window.input(Zaniah::Input::MouseMove.new(position: Zaniah::Point.new(450, 190), modifiers: []))
        end
        click.call(1)
        expect(pixels(window)).to eq(second)
        click.call(2)
        expect(pixels(window)).not_to eq(second)
        click.call(1)
        expect(pixels(window)).to eq(second)
      end
    end
  end

  it "gives a PDF the title and the bookmarks of its headings" do
    bookmarks = lambda do |source|
      found = []
      title = nil
      allow(Okab::Document).to receive(:new).and_wrap_original { |original, **options| title = options[:title]; original.call(**options) }
      allow_any_instance_of(Okab::Document).to receive(:outline).and_wrap_original do |original, text, **options|
        found << [text, options[:level]]
        original.call(text, **options)
      end
      Heze::Renderer.new(width: 300, height: 300).render_pdf(Heze::Markdown.parse(source))
      [title, found]
    end
    require "okab"
    source = "text\n\n## Two *a* `b`\n\n#### Four\n\n### Three\n\n# One\n\n## Last\n\n#{"text\n\n" * 30}# End\n"
    expect(bookmarks.call(source)).to eq(["Two a b", [["Two a b", 0], ["Four", 1], ["Three", 2], ["One", 0], ["Last", 1], ["End", 0]]])
    expect(bookmarks.call("text")).to eq([nil, []])
  end

  it "keeps the parts of a PDF page inside its margins on a page of the theme's color" do
    require "okab"
    require "okab/zaniah_vector"
    parts = []
    allow(Okab::ZaniahVector).to receive(:draw).and_wrap_original { |original, page, part| parts << part; original.call(page, part) }
    fills = {}.compare_by_identity
    allow_any_instance_of(Okab::Page).to receive(:rect).and_wrap_original do |original, *area|
      page = original.call(*area)
      allow(page).to receive(:fill).and_wrap_original { |fill, color| fills[page] ||= [area, color]; fill.call(color) }
      page
    end
    source = "# Title\n\n```ruby\n#{"puts 1\n" * 40}```\n\n> quote\n\n|a|\n|-|\n|b|\n\n# Last\n"
    Heze::Renderer.new(theme: Zaniah::Theme.light, width: 300, height: 200).render_pdf(Heze::Markdown.parse(source))
    paper = Zaniah::Color.parse(Zaniah::Theme.light.colors.background).to_a.first(3)
    expect(fills.values).to eq([[[0, 0, 300, 200], paper]] * parts.length)
    expect(parts.map { |part| [part.width, part.height] }.uniq).to eq([[300, 200]])
    clips = parts.flat_map(&:commands).map(&:clip)
    expect(clips).to all(satisfy { |clip| clip.x >= 0 && clip.y >= 12 && clip.x + clip.width <= 300 && clip.y + clip.height <= 188 })
    expect(parts.flat_map(&:commands).grep(Zaniah::Vector::Shadow)).to be_empty
  end

  it "needs room for three lines on a PDF page" do
    document = Heze::Markdown.parse("a")
    expect(Heze::Renderer.new(width: 400, height: 104).render_pdf(document)).to start_with("%PDF")
    expect { Heze::Renderer.new(width: 400, height: 103).render_pdf(document) }.to raise_error(Heze::Error, "a PDF page needs a height of 104 or more")
    expect(Heze::Renderer.new(width: 2000, height: 136).render_pdf(document)).to start_with("%PDF")
    expect { Heze::Renderer.new(width: 2000, height: 135).render_pdf(document) }.to raise_error(Heze::Error, "a PDF page needs a height of 136 or more")
  end

  it "fits a tall image on one PDF page and reads images again for each document" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "tall.png")
      File.binwrite(path, Zaniah::PNG.encode(10, 400, "\xff\x00\x00\xff".b * 4000))
      document = Heze::Markdown.parse("![tall](tall.png)")
      renderer = Heze::Renderer.new(width: 300, height: 200)
      pages = -> { renderer.render_pdf(document, base_path: dir).scan(%r{/Type /Page\b}).length }
      image = renderer.render(document, base_path: dir, full: true)
      expect(pages.call).to eq(1)
      expect(renderer.render(document, base_path: dir, full: true)).to eq(image)
      File.unlink(path)
      expect(renderer.render_pdf(document, base_path: dir)).to eq(renderer.render_pdf(Heze::Markdown.parse("![tall](tall.png)"), base_path: dir))
    end
  end

  it "notices each change of a watched file once" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "doc.md")
      File.write(path, "a")
      event = Struct.new(:path)
      watch = Struct.new(:events) { def poll(timeout:) = timeout.zero? ? events.tap { self.events = [] } : raise("blocked") }.new([])
      allow(Zaniah::Platform).to receive(:watch).with(dir, latency: 0.5).and_return(watch)
      now = 100.0
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { now }
      watcher = Heze::Watcher.new(path, latency: 0.5)
      expect([watcher.poll, watcher.error]).to eq([false, nil])

      watch.events = [event.new(File.join(dir, "other.md"))]
      expect(watcher.poll).to be(false)
      watch.events = [event.new(File.join(dir, "other.md")), event.new(File.join(dir, ".", "doc.md"))]
      expect([watcher.poll, watcher.poll]).to eq([true, false])

      File.utime(Time.at(1000), Time.at(1000), path)
      now += 0.4
      expect(watcher.poll).to be(false)
      now += 0.1
      expect([watcher.poll, watcher.poll]).to eq([true, false])

      File.unlink(path)
      expect([watcher.poll, watcher.error.message, watcher.poll]).to eq([true, "file not found: #{path}", false])
      File.write(path, "b")
      now += 1
      expect([watcher.poll, watcher.error]).to eq([true, nil])
      now += 1
      expect(watcher.poll).to be(false)

      allow(watch).to receive(:poll).and_raise(IOError, "closed")
      expect([watcher.poll, watcher.error.message]).to eq([false, "closed"])
    end
  end

  it "notices changes where the system cannot watch files" do
    allow(Zaniah::Platform).to receive(:watch).and_raise(IOError)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "doc.md")
      File.write(path, "a")
      watcher = Heze::Watcher.new(path, latency: 0)
      expect(watcher.poll).to be(false)
      File.utime(Time.at(1000), Time.at(1000), path)
      expect([watcher.poll, watcher.error, watcher.poll]).to eq([true, nil, false])
      missing = Heze::Watcher.new(File.join(dir, "missing.md"))
      expect([missing.poll, missing.poll]).to eq([true, false])
    end
  end

  # What the command prints to a terminal or a file, and its status.
  def run_cli(*argv, tty: false)
    out, err = StringIO.new, StringIO.new
    out.define_singleton_method(:tty?) { tty }
    [Heze::CLI.run(argv, out: out, err: err), out.string, err.string]
  end

  it "says what it read, and lists the files of a directory" do
    Dir.mktmpdir do |dir|
      expect(run_cli(dir)).to eq([1, "", "heze: no Markdown files in #{dir}\n"])
      FileUtils.mkdir_p(File.join(dir, "sub"))
      paths = %w[b.md c.md sub/a.md].map { |name| File.join(dir, name) }
      paths.each { |path| File.write(path, "# #{path}\n") }
      File.write(File.join(dir, "a.txt"), "a")
      File.write(File.join(dir, "a.svg"), '<svg width="1" height="1"/>')
      expect(run_cli(dir)).to eq([0, "heze: #{dir} (document)\n#{paths.map { |path| "  #{path}\n" }.join}", ""])
      expect(run_cli(paths[0])).to eq([0, "heze: #{paths[0]} (document)\n", ""])
      expect(run_cli(paths[0], "--backend", "headless", "--no-watch", tty: true)).to eq([0, "heze: #{paths[0]} (document)\n", ""])
      expect(run_cli(File.join(dir, "a.svg"))).to eq([0, "heze: #{File.join(dir, "a.svg")} ()\n", ""])
      expect(run_cli).to eq([1, "", "heze: expected a Markdown file, SVG file, or directory\n"])
    end
  end

  it "opens the preview with the options of the command" do
    Dir.mktmpdir do |dir|
      paths = %w[a.md b.md].map { |name| File.join(dir, name) }
      paths.each { |path| File.write(path, "# #{path}\n") }
      made, shown = nil
      allow(Heze::Renderer).to receive(:new).and_wrap_original { |original, **options| made = options; original.call(**options) }
      allow_any_instance_of(Heze::Renderer).to receive(:show) { |_, document, **options| shown = [document.children.first.text, options] }

      expect(run_cli(dir, tty: true)).to eq([0, "", ""])
      expect(made).to eq(theme: Heze::Theme.resolve(:dark), width: 900, height: 1000)
      expect(shown).to match(["# #{paths[0]}", hash_including(backend: :auto, title: "Heze — #{File.basename(dir)}", files: paths, selected_path: paths[0], watcher: an_instance_of(Heze::Watcher))])
      expect(shown.last[:loader].call(paths[1]).children.first.text).to eq("# #{paths[1]}")

      run_cli(paths[1], "--no-watch", "--backend", "tui", "--theme", "light", "--width", "300", "--height", "200", tty: true)
      expect(made).to eq(theme: Heze::Theme.resolve(:light), width: 300, height: 200)
      expect(shown.last).to include(backend: :tui, title: "Heze — b.md", watcher: nil, files: nil, selected_path: paths[1])

      allow_any_instance_of(Heze::Renderer).to receive(:show).and_raise(IOError, "no display")
      expect(run_cli(paths[1], "--no-watch", tty: true)).to eq([0, "heze: #{paths[1]} (document)\n", "heze: native preview unavailable: no display\n"])
    end
  end

  it "exports with the options of the command" do
    Dir.mktmpdir do |dir|
      path, target = %w[doc.md doc.png].map { |name| File.join(dir, name) }
      File.write(path, "# Title\n\n#{"text\n\n" * 20}")
      document = Heze.load(path)
      renderer = Heze::Renderer.new(theme: Heze::Theme.resolve(:light), width: 300, height: 100)
      { [] => false, ["--full"] => true }.each do |options, full|
        expect(run_cli(path, "--export", target, "--theme", "light", "--width", "300", "--height", "100", *options, tty: true)).to eq([0, "", ""])
        expect(File.binread(target)).to eq(renderer.render(document, full: full))
      end
      expect(run_cli(path, "--export", File.join(dir, "missing", "a.png"))).to match([1, "", /\Aheze: No such file or directory/])
    end
  end

  it "keeps watching after an error until it is interrupted" do
    Dir.mktmpdir do |dir|
      path, target = %w[doc.md doc.png].map { |name| File.join(dir, name) }
      File.write(path, "# One\n")
      steps = [-> { File.unlink(path) }, -> { File.write(path, "# Two\n") }, -> {}, -> { raise Interrupt }]
      allow(Heze::CLI).to receive(:sleep) { steps.shift.call }
      expect(run_cli(path, "--watch", "--export", target)).to eq([0, "heze: updated #{path}\nheze: stopped\n", "heze: file not found: #{path}\n"])
      expect(File.binread(target)).to eq(Heze::Renderer.new.render(Heze.load(path)))

      steps = [-> { File.utime(Time.at(1000), Time.at(1000), path) }, -> { raise Interrupt }]
      expect(run_cli(path, "--backend", "headless", tty: true)).to eq([0, "heze: #{path} (document)\nheze: updated #{path}\nheze: stopped\n", ""])
      expect(run_cli(path, "--backend", "headless", "--no-watch", tty: true).first).to eq(0)
    end
  end
end
