# frozen_string_literal: true

require "optparse"
require "kramdown"
require "kramdown-parser-gfm"
require "zaniah"
require "zaniah/ui"
begin
  require "auva"
rescue LoadError
end
begin
  require "menkar"
rescue LoadError
  # The fallback keeps the parser useful while an optional local Menkar checkout is used.
end
require_relative "heze/version"

module Heze
  class Error < StandardError; end
  # runs splits the text into [text, style] pairs, whose styles are bold, italic, code, strikethrough, link, and note.
  Node = Data.define(:type, :text, :children, :attributes, :runs) do
    def initialize(text:, runs: [[text.to_s, {}]], **) = super
  end

  module Source
    module_function

    def read(path)
      bytes = File.binread(path)
      if defined?(Menkar)
        detection = Menkar.detect(bytes)
        raise Error, "binary input: #{path}" if detection.binary
        return japanese_fallback(bytes, Menkar.decode(bytes, detection), detection).delete_prefix("\uFEFF")
      end
      bytes.force_encoding(Encoding::UTF_8)
      raise Error, "invalid UTF-8 input: #{path}" unless bytes.valid_encoding?
      bytes.delete_prefix("\uFEFF")
    rescue Errno::ENOENT
      raise Error, "file not found: #{path}"
    end

    def japanese_fallback(bytes, text, detection)
      return text unless detection.encoding == Encoding::GBK

      candidate = bytes.dup.force_encoding(Encoding::Windows_31J).encode(Encoding::UTF_8)
      japanese_score(candidate) > japanese_score(text) ? candidate : text
    rescue EncodingError
      text
    end

    def japanese_score(text)
      text.scan(/[ぁ-ゟ゠-ヿ]/).length
    end
    private_class_method :japanese_fallback, :japanese_score
  end

  module Markdown
    TYPOGRAPHY = {laquo_space: "« ", raquo_space: " »"}.freeze
    module_function

    def parse(text)
      text = text.to_s.delete_prefix("\uFEFF")
      document = Kramdown::Document.new(text, input: "GFM")
      Node.new(type: :document, text: nil, children: document.root.children.map { |node| map(node) }, attributes: {})
    rescue StandardError => error
      raise Error, "markdown parse failed: #{error.message}"
    end

    def map(node)
      children = node.children.map { |child| map(child) }
      attributes = node.attr.dup
      attributes["language"] = node.options[:lang] if node.type == :codeblock && node.options[:lang]
      attributes["level"] = node.options[:level] if node.type == :header
      runs = runs(node, children)
      Node.new(type: node.type, text: runs.map(&:first).join, children: children, attributes: attributes, runs: runs)
    end

    # Reads the already mapped children, so nesting depth does not multiply the work.
    def runs(node, children)
      case node.type
      when :smart_quote, :typographic_sym then plain(TYPOGRAPHY.fetch(node.value) { Kramdown::Utils::Entities.entity(node.value.to_s).char })
      when :entity then plain(node.value.char)
      when :strong then styled(node, children, bold: true)
      when :em then styled(node, children, italic: true)
      when :codespan, :codeblock then [[node.value.to_s, {code: true}]]
      when :a then link(node, children)
      when :img then plain(image_text(node))
      when :header then plain("#{"#" * node.options.fetch(:level, 1)} ") + flow(node, children)
      when :ul then join(children.map { |item| prefix("• ", item.runs) })
      when :ol
        first = node.options[:first_list_marker].to_i
        join(children.map.with_index(first.zero? ? 1 : first) { |item, number| prefix("#{number}. ", item.runs) })
      when :blockquote then prefix("│ ", flow(node, children), "│ ")
      when :table then join(children.flat_map(&:children).map { |row| join(row.children.map(&:runs), " | ") })
      when :hr then plain("---")
      when :footnote then plain("[^#{node.options[:name]}]")
      when :blank, :br, :comment, :xml_comment, :xml_pi then []
      when :html_element then html_runs(node, children)
      else node.children.empty? ? plain(node.value.to_s) : flow(node, children)
      end
    end

    def html_runs(node, children)
      case node.value
      when "input" then plain(node.attr["type"] == "checkbox" ? (node.attr.key?("checked") ? "[x] " : "[ ] ") : "")
      when "img" then plain(image_text(node))
      when "br" then plain("\n")
      when "script", "style" then []
      when "b", "strong" then styled(node, children, bold: true)
      when "i", "em" then styled(node, children, italic: true)
      when "del", "s", "strike" then styled(node, children, strikethrough: true)
      when "code", "kbd", "samp" then styled(node, children, code: true)
      else flow(node, children)
      end
    end

    def flow(node, children)
      return children.flat_map(&:runs) unless node.children.any?(&:block?)
      join(children.reject { |child| child.text.strip.empty? }.map { |child| chomp(child.runs) })
    end

    # An autolink already shows where it leads.
    def link(node, children)
      label, href = styled(node, children, link: true), node.attr["href"].to_s
      label.map(&:first).join == href.delete_prefix("mailto:") ? label : label + [[" (#{href})", {note: true}]]
    end

    def image_text(node) = "[image: #{node.attr["alt"] || node.attr["src"]}]"

    def plain(text) = [[text, {}]]
    def styled(node, children, **style) = flow(node, children).map { |text, inner| [text, style.merge(inner)] }

    def join(parts, separator = "\n")
      parts.flat_map.with_index { |runs, index| index.zero? ? runs : [[separator, {}], *runs] }
    end

    def chomp(runs)
      *rest, (text, style) = runs
      text&.end_with?("\n") ? [*rest, [text.chomp, style]] : runs
    end

    def prefix(marker, runs, continuation = " " * marker.length)
      lines = [[]]
      runs.each do |text, style|
        text.split(/(\n)/).each { |part| part == "\n" ? lines << [] : lines.last << [part, style] unless part.empty? }
      end
      lines.pop if lines.last.empty?
      join(lines.map.with_index { |line, index| [[index.zero? ? marker : continuation, {}], *line] })
    end
    private_class_method :runs, :html_runs, :flow, :link, :image_text, :plain, :styled, :join, :chomp, :prefix
  end

  module Highlight
    module_function

    def tokens(node)
      return [] unless node&.type == :codeblock
      require "antares"
      require "rouge"
      lexer = Rouge::Lexer.find_fancy(node.attributes["language"].to_s)
      lines = node.text.to_s.lines
      highlighter = Antares::Highlighter.new(lexer: lexer, lines: ->(index) { lines[index] }, line_count: -> { lines.length })
      highlighter.tokens_in(0...lines.length)
    rescue LoadError, Rouge::Guesser::Ambiguous
      node.text.to_s.lines.map { |line| [[nil, line]] }
    rescue StandardError
      node.text.to_s.lines.map { |line| [[nil, line]] }
    end
  end

  module SVG
    module_function

    def parse(path)
      # Zaniah resolves paints, clips, and masks while drawing, so draw once to report them here.
      Zaniah::SVG.open(path).tap { |svg| svg.texture(width: 1, height: 1) }
    rescue ArgumentError => error
      raise Error, error.message
    rescue Errno::ENOENT
      raise Error, "SVG file not found: #{path}"
    end
  end

  module Theme
    module_function

    def resolve(value)
      return value if value.respond_to?(:colors)
      return Auva.load(value) if defined?(Auva) && File.file?(value.to_s)
      return Auva.builtin(value) if defined?(Auva)
      Zaniah::Theme.public_send(value.to_s)
    rescue StandardError
      raise Error, "unknown theme: #{value}"
    end
  end

  module Directory
    module_function

    def markdown(path) = Dir.glob("**/*.md", base: path).sort.map { |entry| File.join(path, entry) }
  end

  def self.load(path)
    File.extname(path).downcase == ".svg" ? SVG.parse(path) : Markdown.parse(Source.read(path))
  end

  class Renderer
    IMAGE_CACHE_LIMIT = 32
    PIXEL_LIMIT = 32_000_000

    def initialize(theme: Zaniah::Theme.dark, width: 900, height: 1000)
      @theme, @width, @height, @images = theme, width, height, {}.compare_by_identity
      # The bundled font keeps Latin text identical across machines; installed fonts
      # only supply the characters it lacks.
      @font = Zaniah::TextSystem::FontDB.new(paths: []).find(family: theme.typography.font_sans)
      @font_db = Zaniah::TextSystem::FontDB.new
      @text_system = Zaniah::TextSystem::Renderer.new(font: @font, font_db: @font_db)
    end

    # With full, the image is as tall as the document instead of the viewport.
    def render(document, base_path: nil, full: false)
      height = full ? full_height(document, base_path) : @height
      draw(height, -> { element(document, base_path: base_path).first }) do |window|
        device = window.device
        Zaniah::PNG.encode(device.width.to_i, device.height.to_i, device.pixels)
      end
    end

    def show(document, backend: :auto, title: "Heze", watcher: nil, loader: nil, files: nil, selected_path: nil)
      selected = backend == :auto ? (RUBY_PLATFORM.include?("darwin") ? :mac : RUBY_PLATFORM.match?(/mswin|mingw/) ? :windows : :linux) : backend
      app = Zaniah::App.new
      window = app.open_window(backend: selected, width: @width, height: @height, title: title)
      app.global(:theme, @theme)
      window.text_system = @text_system
      current = document
      error = nil
      current_path = selected_path
      scroll_view = nil
      load_document = lambda do |path|
        loader.parameters.empty? ? loader.call : loader.call(path)
      end if loader
      window.draw do
        offset = scroll_view&.scroll_state&.offset
        view, next_scroll_view = element(current, files: files, selected_path: current_path,
          base_path: current_path && File.dirname(current_path), on_select: lambda do |path|
          begin
            current = load_document.call(path)
            current_path = path
            watcher &&= Watcher.new(path)
            error = nil
          rescue StandardError => load_error
            error = load_error
          end
          window.request_frame
        end)
        next_scroll_view.scroll_state.offset = offset if offset && next_scroll_view
        scroll_view = next_scroll_view
        error ? view.child(Zaniah::Text.new("heze: #{error.message}", size: 16, color: @theme.colors.danger)) : view
      end
      window.on_tick do
        next unless watcher&.poll
        if watcher.error
          error = watcher.error
        elsif loader
          begin
            current = load_document.call(current_path)
            error = nil
          rescue StandardError => load_error
            error = load_error
          end
        end
        window.request_frame
      end
      window.run
    ensure
      window&.close
    end

    private

    def draw(height, content)
      app = Zaniah::App.new
      window = app.open_window(backend: :headless, width: @width, height: height)
      app.global(:theme, @theme)
      window.text_system = @text_system
      window.draw { content.call }
      window.tick
      yield window
    ensure
      window&.close
    end

    def full_height(document, base_path)
      height = if document.is_a?(Zaniah::SVG)
        document.height + 64
      else
        # Overscanning every row makes the list measure all of them in one small frame.
        view, scroll = element(document, base_path: base_path, overscan: document.children.length)
        draw(1, -> { view }) { scroll.total_height }
      end
      height = [height.ceil, 1].max
      return height if @width * height <= PIXEL_LIMIT
      raise Error, "the full document is #{height} pixels tall; at width #{@width} the limit is #{PIXEL_LIMIT / @width}"
    end

    def element(document, files: nil, selected_path: nil, base_path: nil, on_select: nil, overscan: 2)
      if document.is_a?(Zaniah::SVG)
        root = Zaniah::Div.new.p(32).bg(@theme.colors.background).child(document)
        [root, nil]
      else
        nodes = document.children.first(50_000)
        scroll = Zaniah::List.new(count: nodes.length, estimated_height: 40, overscan: overscan) do |index|
          Zaniah::Div.new.p([7, 0]).child(render_node(nodes[index], base_path: base_path))
        end.flex_1
        return [Zaniah::Div.new.flex_col.bg(@theme.colors.background).child(scroll), scroll] unless files&.any?

        sidebar = Zaniah::UI::Sidebar.new(width: 240)
        files.each do |path|
          variant = path == selected_path ? :secondary : :ghost
          sidebar.child(Zaniah::UI::Button.new(File.basename(path), size: :sm, variant: variant).w_full
            .on_click { on_select&.call(path) })
        end
        [Zaniah::Div.new.flex_row.bg(@theme.colors.background).child(sidebar).child(scroll), scroll]
      end
    end

    def render_node(node, base_path: nil)
      case node.type
      when :header
        size = {1 => :xl, 2 => :lg, 3 => :md}.fetch(node.attributes.fetch("level", 3).to_i, :sm)
        text_view(node, size: size)
      when :codeblock
        runs = Highlight.tokens(node).flat_map { |line| line.map { |token, text| {text: text, color: syntax_color(token)} } }
        Zaniah::UI::Card.new(Zaniah::UI::Label.new(node.attributes["language"] || "code", tone: :muted, size: :xs),
          Zaniah::UI::RichText.new(runs, selectable: false))
      when :blockquote
        Zaniah::Div.new.flex_row.gap(10).border(1).border_color(@theme.colors.accent).p(12)
          .child(text_view(node))
      when :table
        header, *rows = node.children.flat_map(&:children).map { |row| row.children.map { |cell| cell.text.strip } }
        width = [@width / header.length, 160].max
        columns = header.map.with_index { |label, index| {key: :"column#{index}", label: label, width: width, sortable: false, resizable: false} }
        Zaniah::UI::Table.new(rows.map { |row| row.each_with_index.to_h { |cell, index| [:"column#{index}", cell] } }, columns: columns,
          height: rows.length * 32 + 40, selection: :none)
      when :hr
        Zaniah::UI::Divider.new
      when :p
        images = paragraph_images(node, base_path) or return text_view(node)
        Zaniah::Div.new.flex_col.gap(8).children(images)
      else
        text_view(node)
      end
    rescue StandardError => error
      Zaniah::UI::EmptyState.new("Preview error", message: error.message)
    end

    def text_view(node, size: :md)
      # Before 0.7, Zaniah's rich text could not wrap a run or change its font.
      if node.runs.all? { |_, style| style.empty? } || !Zaniah::UI::RichText.const_defined?(:STYLE_KEYS)
        return Zaniah::UI::Label.new(node.text.to_s, size: size, wrap: :word)
      end
      size = @theme.typography.public_send(:"size_#{size}")
      Zaniah::UI::RichText.new(node.runs.map { |text, style| {text: text, **run_style(style)} }, selectable: false).style(font_size: size)
    end

    def run_style(style)
      font = font_for(style)
      colors = @theme.colors
      result = {font: font, color: colors.text}
      # The bundled font has one face, so emphasis falls back to a color.
      result[:color] = colors.info if style[:link] || ((style[:bold] || style[:italic]) && font.equal?(@font))
      result[:color] = colors.warning if style[:code]
      result[:color] = colors.text_muted if style[:note] || style[:strikethrough]
      result[:underline] = :single if style[:link]
      result[:strikethrough] = true if style[:strikethrough]
      result.slice(*Zaniah::UI::RichText::STYLE_KEYS)
    end

    # An installed bold or italic face of the same family, or else the font of plain text.
    def font_for(style)
      return @font unless style[:bold] || style[:italic]
      @faces ||= {}
      @faces[[style[:bold], style[:italic]]] ||= begin
        face = @font_db.find(family: @font.family, weight: style[:bold] ? 700 : 400, style: style[:italic] ? :italic : :normal)
        face.family == @font.family ? face : @font
      end
    end

    def paragraph_images(node, base_path)
      images = node.children.reject { |child| child.text.to_s.strip.empty? }
      return if images.empty? || images.any? { |child| child.type != :img }
      paths = images.map { |image| File.expand_path(image.attributes["src"].to_s, base_path || Dir.pwd) }
      return unless paths.all? { |path| File.file?(path) }
      images.zip(paths).map { |image, path| cached_image(image, path) }
    end

    # The native preview rebuilds visible rows every frame, and decoding is slow.
    def cached_image(node, path)
      @images.clear if @images.length >= IMAGE_CACHE_LIMIT
      @images[node] ||= Zaniah::Image.new(path).then do |image|
        next image unless image.respond_to?(:texture)
        width, height = image.texture.width, image.texture.height
        scale = [@width.to_f / width, 1].min
        image.style(width: width * scale, height: height * scale)
      end
    end

    def syntax_color(token)
      shortname = token.respond_to?(:shortname) ? token.shortname.to_s : ""
      case shortname
      when /\A[kc]/ then @theme.colors.text_muted
      when /\An/ then @theme.colors.accent
      when /\A(?:s|dl)/ then @theme.colors.success
      when /\Am/ then @theme.colors.warning
      else @theme.colors.text
      end
    end
  end

  class Watcher
    attr_reader :error

    def initialize(path, latency: 0.1)
      @path, @latency, @last, @event_at = path, latency, (File.mtime(path) rescue nil), 0.0
      @watch = begin
        Zaniah::Platform.watch(File.dirname(path), latency: latency)
      rescue StandardError
        nil # poll still compares modification times
      end
    end

    def poll
      unless File.file?(@path)
        changed = @error.nil?
        @error = Error.new("file not found: #{@path}")
        return changed
      end
      if @error
        @error = nil
        return true
      end
      events = @watch ? @watch.poll(timeout: 0) : []
      changed = events.any? { |event| File.expand_path(event.path) == File.expand_path(@path) }
      changed ||= File.file?(@path) && File.mtime(@path) != @last
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return false if changed && now - @event_at < @latency
      @event_at = now if changed
      @last = File.mtime(@path) if changed && File.file?(@path)
      @error = nil if changed
      changed
    rescue StandardError => error
      @error = error
      false
    end
  end

  class CLI
    BACKENDS = %i[auto headless tui mac linux windows].freeze

    def self.run(argv, out: $stdout, err: $stderr)
      options = {export: nil, width: 900, height: 1000, theme: :dark, backend: :auto}
      OptionParser.new do |opts|
        opts.banner = "Usage: heze PATH [options]"
        opts.on("--export PATH") { |v| options[:export] = v }
        opts.on("--width N", Integer) { |v| options[:width] = v }
        opts.on("--height N", Integer) { |v| options[:height] = v }
        opts.on("--full", "Export the whole document instead of one viewport") { options[:full] = true }
        opts.on("--theme NAME") { |v| options[:theme] = v }
        opts.on("--backend NAME") do |value|
          backend = value.to_sym
          raise Error, "unknown backend: #{value}" unless BACKENDS.include?(backend)
          options[:backend] = backend
        end
        opts.on("--no-watch") { options[:no_watch] = true }
        opts.on("--watch") { options[:watch] = true }
      end.parse!(argv)
      path = argv.first or raise Error, "expected a Markdown file, SVG file, or directory"
      files = Directory.markdown(path) if File.directory?(path)
      raise Error, "no Markdown files in #{path}" if files&.empty?
      target = files ? files.first : path
      document = Heze.load(target)
      summary = "heze: #{path} (#{document.type if document.respond_to?(:type)})"
      if options[:export]
        export(document, target, options)
      elsif out.tty? && options[:backend] != :headless
        renderer = renderer(options)
        begin
          renderer.show(
            document, backend: options[:backend], title: "Heze — #{File.basename(path)}",
            watcher: options[:no_watch] ? nil : Watcher.new(target), loader: Heze.method(:load), files: files, selected_path: target
          )
          return 0
        rescue StandardError => error
          err.puts "heze: native preview unavailable: #{error.message}"
          out.puts summary
        end
      else
        out.puts summary
        files&.each { |entry| out.puts "  #{entry}" }
      end
      watch = options[:watch] || (!options[:no_watch] && !options[:export] && out.tty?)
      watch(target, options, out: out, err: err) if watch
      0
    rescue OptionParser::ParseError, SystemCallError, ArgumentError, Zaniah::Error, Error => error
      err.puts "heze: #{error.message}"
      1
    end

    def self.renderer(options)
      Renderer.new(theme: Theme.resolve(options[:theme]), width: options[:width], height: options[:height])
    end

    def self.export(document, target, options)
      File.binwrite(options[:export], renderer(options).render(document, base_path: File.dirname(File.expand_path(target)), full: options[:full]))
    end

    def self.watch(target, options, out:, err:)
      watcher = Watcher.new(target)
      loop do
        sleep 0.1
        next unless watcher.poll
        begin
          document = Heze.load(target)
          export(document, target, options) if options[:export]
          out.puts "heze: updated #{target}"
        rescue StandardError => error
          err.puts "heze: #{error.message}"
        end
      end
    rescue Interrupt
      out.puts "heze: stopped"
    end
    private_class_method :renderer, :export, :watch
  end
end
