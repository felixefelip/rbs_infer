# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # The checker of Steep's Rust port, loaded as the `steep_ext` extension
      # (felixefelip/steep#929). `RBS_INFER_BRIDGE` says who answers a query:
      # `ruby` (the default), `rust`, or `compare`, where Ruby answers and every
      # answer Rust gives otherwise is logged.
      module RustChecker
        MODES = %w[ruby compare rust].freeze

        module_function

        def mode
          mode = ENV.fetch("RBS_INFER_BRIDGE", "ruby")
          raise ArgumentError, "RBS_INFER_BRIDGE must be one of #{MODES.join(", ")}" unless MODES.include?(mode)

          mode
        end

        def enabled? = mode != "ruby"

        def load!
          return if defined?(::SteepRust::Session)

          require ENV.fetch("RBS_INFER_STEEP_EXT") {
            raise ArgumentError, "RBS_INFER_STEEP_EXT must name the built steep_ext.so"
          }
        end

        # One session per environment, base dir and corpus.
        def session(bucket, base_dir:, source_files:)
          load!
          sessions = (bucket[:rust_sessions] ||= {})
          sessions[[base_dir, source_files]] ||= ::SteepRust::Session.new(
            signatures, base_dir.to_s, source_files.map { |path| File.expand_path(path) }, false, false
          )
        end

        def signatures
          env = SteepEnvironment.definition_builder.env
          env.sources.filter_map do |source|
            next unless source.is_a?(RBS::Source::RBS)

            [source.buffer.name.to_s, source.buffer.content]
          end
        end

        def keyed(rows)
          rows.each_with_object({}) do |(first_line, column, last_line, last_column, answer), result|
            type = TypeFormatter.format_answer(answer)
            next if block_given? && !yield(type)

            result[SteepBridge.expression_key(first_line, column, last_line, last_column)] = type
          end
        end

        def compare(query, file, ruby)
          return unless mode == "compare"

          report(query, file, ruby, yield)
        rescue StandardError => e
          log("#{query} #{file || "(no file)"}: #{e.class}: #{e.message}")
        end

        def report(query, file, ruby, rust)
          return if ruby == rust

          log("#{query} #{file || "(no file)"}: #{difference(ruby, rust)}")
        end

        def difference(ruby, rust)
          return array_differences(ruby, rust) if ruby.is_a?(Array) && rust.is_a?(Array)
          return "ruby=#{ruby.inspect} rust=#{rust.inspect}" unless ruby.is_a?(Hash)

          differing = (ruby.keys | rust.keys).reject { |key| ruby.fetch(key, nil) == rust.fetch(key, nil) }
          "#{differing.size} differ\n#{differences(differing, ruby, rust).join("\n")}"
        end

        def array_differences(ruby, rust)
          return "same elements, in another order" if (ruby - rust).empty? && (rust - ruby).empty?

          "only ruby=#{(ruby - rust).inspect} only rust=#{(rust - ruby).inspect}"
        end

        def differences(keys, ruby, rust)
          keys.map { |key| "  #{key}: ruby=#{ruby.fetch(key, nil).inspect} rust=#{rust.fetch(key, nil).inspect}" }
        end

        def log(text)
          path = ENV.fetch("RBS_INFER_BRIDGE_LOG", nil)
          return warn("[rbs_infer bridge] #{text}") unless path

          File.open(path, "a") { |file| file.puts(text) }
        end
      end
    end
  end
end
