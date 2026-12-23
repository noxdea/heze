# frozen_string_literal: true

require "optparse"
require "pathname"
require "antares"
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
  Node = Data.define(:type, :text, :children, :attributes)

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
      Node.new(type: node.type, text: text(node, children), children: children, attributes: attributes)
    end

    # Reads the already mapped children, so nesting depth does not multiply the work.
    def text(node, children)
      case node.type
      when :smart_quote, :typographic_sym then TYPOGRAPHY.fetch(node.value) { Kramdown::Utils::Entities.entity(node.value.to_s).char }
      when :entity then node.value.char
      when :a then "#{flow(node, children)} (#{node.attr["href"]})"
      when :img then image_text(node)
      when :header then "#{"#" * node.options.fetch(:level, 1)} #{flow(node, children)}"
      when :ul then children.map { |item| prefix("• ", item.text) }.join("\n")
      when :ol
        first = node.options[:first_list_marker].to_i
        children.map.with_index(first.zero? ? 1 : first) { |item, number| prefix("#{number}. ", item.text) }.join("\n")
      when :blockquote then prefix("│ ", flow(node, children), "│ ")
      when :table then children.flat_map(&:children).map { |row| row.children.map(&:text).join(" | ") }.join("\n")
      when :hr then "---"
      when :footnote then "[^#{node.options[:name]}]"
      when :blank, :br, :comment, :xml_comment, :xml_pi then ""
      when :html_element then html_text(node, children)
      else node.children.empty? ? node.value.to_s : flow(node, children)
      end
    end

    def html_text(node, children)
      case node.value
      when "input" then node.attr["type"] == "checkbox" ? (node.attr.key?("checked") ? "[x] " : "[ ] ") : ""
      when "img" then image_text(node)
      when "br" then "\n"
      when "script", "style" then ""
      else flow(node, children)
      end
    end

    def flow(node, children)
      return children.map(&:text).join unless node.children.any?(&:block?)
      children.map { |child| child.text.chomp }.reject { |value| value.strip.empty? }.join("\n")
    end

    def image_text(node) = "[image: #{node.attr["alt"] || node.attr["src"]}]"

    def prefix(marker, value, continuation = " " * marker.length)
      value.lines(chomp: true).map.with_index { |line, index| "#{index.zero? ? marker : continuation}#{line}" }.join("\n")
    end
    private_class_method :text, :html_text, :flow, :image_text, :prefix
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
      source = File.binread(path)
      raise Error, "unsupported SVG feature: #{Regexp.last_match(1)}" if source.match(/<(filter|mask|text|linearGradient|radialGradient)\b/i)
      Zaniah::SVG.open(path)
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

    def markdown(path) = Dir[File.join(path, "**/*.md")].sort
  end

  class Renderer
    IMAGE_CACHE_LIMIT = 32

    def initialize(theme: Zaniah::Theme.dark, width: 900, height: 1000)
      @theme, @width, @height, @images = theme, width, height, {}.compare_by_identity
      # The bundled font keeps Latin text identical across machines; installed fonts
      # only supply the characters it lacks.
      @font = Zaniah::TextSystem::FontDB.new(paths: []).find(family: theme.typography.font_sans)
      @font_db = Zaniah::TextSystem::FontDB.new
      @text_system = Zaniah::TextSystem::Renderer.new(font: @font, font_db: @font_db)
    rescue StandardError
      @font_db = @font = @text_system = nil
    end

    def render(document, base_path: nil)
      app = Zaniah::App.new
      window = app.open_window(backend: :headless, width: @width, height: @height)
      app.global(:theme, @theme)
      window.text_system = @text_system if @text_system
      window.draw { element(document, base_path: base_path).first }
      window.tick
      device = window.device
      Zaniah::PNG.encode(device.width.to_i, device.height.to_i, device.pixels)
    ensure
      window&.close
    end

    def show(document, backend: :auto, title: "Heze", watcher: nil, loader: nil, files: nil, selected_path: nil)
      selected = backend == :auto ? (RUBY_PLATFORM.include?("darwin") ? :mac : RUBY_PLATFORM.match?(/mswin|mingw/) ? :windows : :linux) : backend
      app = Zaniah::App.new
      window = app.open_window(backend: selected, width: @width, height: @height, title: title)
      app.global(:theme, @theme)
      window.text_system = @text_system if @text_system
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
            watcher = Watcher.new(path)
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

    def element(document, files: nil, selected_path: nil, base_path: nil, on_select: nil)
      if document.is_a?(Zaniah::SVG)
        root = Zaniah::Div.new.p(32).bg(@theme.colors.background).child(document)
        [root, nil]
      else
        nodes = document.children.first(50_000)
        scroll = Zaniah::List.new(count: nodes.length, estimated_height: 40) do |index|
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
        Zaniah::UI::Label.new(node.text.to_s, size: size, wrap: :word)
      when :codeblock
        runs = Highlight.tokens(node).flat_map { |line| line.map { |token, text| {text: text, color: syntax_color(token)} } }
        Zaniah::UI::Card.new(Zaniah::UI::Label.new(node.attributes["language"] || "code", tone: :muted, size: :xs),
          Zaniah::UI::RichText.new(runs, selectable: false))
      when :blockquote
        Zaniah::Div.new.flex_row.gap(10).border(1).border_color(@theme.colors.accent).p(12)
          .child(Zaniah::UI::Label.new(node.text.to_s, wrap: :word))
      when :table
        header, *rows = node.children.flat_map(&:children).map { |row| row.children.map { |cell| cell.text.strip } }
        width = [@width / header.length, 160].max
        columns = header.map.with_index { |label, index| {key: :"column#{index}", label: label, width: width, sortable: false, resizable: false} }
        Zaniah::UI::Table.new(rows.map { |row| row.each_with_index.to_h { |cell, index| [:"column#{index}", cell] } }, columns: columns,
          height: rows.length * 32 + 40, selection: :none)
      when :hr
        Zaniah::UI::Divider.new
      when :p
        images = paragraph_images(node, base_path) or return Zaniah::UI::Label.new(node.text.to_s, wrap: :word)
        Zaniah::Div.new.flex_col.gap(8).children(images)
      else
        Zaniah::UI::Label.new(node.text.to_s, wrap: :word)
      end
    rescue StandardError => error
      Zaniah::UI::EmptyState.new("Preview error", message: error.message)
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
      @watch = defined?(Zaniah::Platform) && Zaniah::Platform.watch(File.dirname(path), latency: latency)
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
        opts.on("--theme NAME") { |v| options[:theme] = v }
        opts.on("--backend NAME") do |value|
          backend = value.to_sym
          raise Error, "unknown backend: #{value}" unless BACKENDS.include?(backend)
          options[:backend] = backend
        end
        opts.on("--no-watch") { options[:no_watch] = true }
        opts.on("--watch") { options[:watch] = true }
      end.parse!(argv)
      path = argv.fetch(0)
      document_path = if File.directory?(path)
        Directory.markdown(path).first or raise Error, "no Markdown files in #{path}"
      elsif File.extname(path).downcase == ".svg"
        path
      else
        path
      end
      document = File.extname(document_path).downcase == ".svg" ? SVG.parse(document_path) : Markdown.parse(Source.read(document_path))
      if options[:export]
        bytes = Renderer.new(theme: Theme.resolve(options[:theme]), width: options[:width], height: options[:height]).render(
          document, base_path: File.dirname(File.expand_path(document_path))
        )
        File.binwrite(options[:export], bytes)
      elsif out.tty? && options[:backend] != :headless
        begin
          target = File.directory?(path) ? Directory.markdown(path).first : path
          files = File.directory?(path) ? Directory.markdown(path) : nil
          watcher = options[:no_watch] || !target ? nil : Watcher.new(target)
          loader = target && ->(selected = target) { Markdown.parse(Source.read(selected)) }
          Renderer.new(theme: Theme.resolve(options[:theme]), width: options[:width], height: options[:height]).show(
            document, backend: options[:backend], title: "Heze — #{File.basename(path)}", watcher: watcher, loader: loader,
            files: files, selected_path: target
          )
        rescue StandardError => error
          err.puts "heze: native preview unavailable: #{error.message}"
          out.puts "heze: #{path} (#{document.type if document.respond_to?(:type)})"
        end
      else
        out.puts "heze: #{path} (#{document.type if document.respond_to?(:type)})"
        Directory.markdown(path).each { |entry| out.puts "  #{entry}" } if File.directory?(path)
      end
      watch = options[:watch] || (!options[:no_watch] && !options[:export] && out.tty?)
      watch(path, options, out: out, err: err) if watch
      0
    rescue OptionParser::ParseError, KeyError, Error => error
      err.puts "heze: #{error.message}"
      1
    end

    def self.watch(path, options, out:, err:)
      target = File.directory?(path) ? Directory.markdown(path).first : path
      return unless target
      watcher = Watcher.new(target)
      loop do
        sleep 0.1
        next unless watcher.poll
        begin
          document = Markdown.parse(Source.read(target))
          if options[:export]
            png = Renderer.new(theme: Theme.resolve(options[:theme]), width: options[:width], height: options[:height]).render(
              document, base_path: File.dirname(File.expand_path(target))
            )
            File.binwrite(options[:export], png)
          end
          out.puts "heze: updated #{target}"
        rescue StandardError => error
          err.puts "heze: #{error.message}"
        end
      end
    rescue Interrupt
      out.puts "heze: stopped"
    end
    private_class_method :watch
  end
end
