#!/usr/bin/ruby
# Compare SDK link names with the Intel Catalyst lookup paths. Only Xcode's
# SDK is parsed as YAML. Guest executables are inspected as data by dyld_info.
require 'fileutils'
require 'json'
require 'open3'
require 'set'
require 'tmpdir'
require 'yaml'

def capture(*args)
  output, status = Open3.capture2(*args)
  abort "Failed: #{args.first} #{args[1]}" unless status.success?
  output.strip
end

def device?(record)
  record.fetch('targets').any? { |target| target.end_with?('-ios') }
end

def sdk_exports(sdk)
  paths = Dir.glob(sdk + '/System/Library/Frameworks/*.framework/*.tbd').select do |path|
    File.basename(path, '.tbd') == File.basename(File.dirname(path), '.framework')
  end
  paths += Dir.glob(sdk + '/usr/lib/swift/*.tbd')
  abort 'No SDK stubs found' if paths.empty?
  entries = {}
  roots = Set.new
  paths.sort.each do |path|
    docs = YAML.load_stream(File.read(path))
    roots << docs.first.fetch('install-name') if device?(docs.first)
    docs.select { |doc| device?(doc) }.each do |doc|
      abort "Unexpected SDK format in #{path}" unless doc['tbd-version'] == 4
      symbols, libraries = entries[doc.fetch('install-name')] ||= [Set.new, Set.new]
      (doc['exports'].to_a + doc['reexports'].to_a).select { |r| device?(r) }.each do |r|
        %w[symbols weak-symbols thread-local-symbols].each { |k| symbols.merge(r[k].to_a) }
        r['objc-classes'].to_a.each { |k| symbols << "_OBJC_CLASS_$_#{k}" << "_OBJC_METACLASS_$_#{k}" }
        r['objc-ivars'].to_a.each { |k| symbols << "_OBJC_IVAR_$_#{k}" }
        r['objc-eh-types'].to_a.each { |k| symbols << "_OBJC_EHTYPE_$_#{k}" }
      end
      doc['reexported-libraries'].to_a.each { |r| libraries.merge(r.fetch('libraries')) if device?(r) }
    end
  end
  # Follow only re-exports described by the scanned SDK files, including
  # embedded stubs. Cyclic re-exports must not double count a name.
  roots.map do |root|
    seen = Set.new
    symbols = Set.new
    todo = [root]
    until todo.empty?
      name = todo.pop
      next unless seen.add?(name) && entries[name]
      symbols.merge(entries[name][0])
      todo.concat(entries[name][1].to_a)
    end
    symbols.delete_if { |s| !s.start_with?('_') || s.start_with?('_$ld$') }
    [root, symbols]
  end.to_h
end

def probe(exports)
  runtime = Hash.new { |h, k| h[k] = Set.new }
  routes = {}
  gaps = {}
  Dir.mktmpdir('ipa-probe-') do |dir|
    binary = File.join(dir, 'probe')
    sdk = capture('xcrun', '--sdk', 'macosx', '--show-sdk-path')
    system('xcrun', 'clang', '-target', 'x86_64-apple-ios18.0-macabi', '-O2', '-isysroot',
           sdk, File.join(__dir__, 'IPAProbe.c'), '-o', binary, exception: true)
    File.open(dir + '/input', 'w') do |io|
      exports.each do |path, symbols|
        io.puts ">#{path}"
        symbols.each { |s| io.puts s }
      end
    end
    system(binary, in: dir + '/input', out: dir + '/result', exception: true)
    path = nil
    File.foreach(dir + '/result', chomp: true) do |line|
      if line.start_with?('>')
        path, route = line[1..-1].split(' ')
        routes[path] = route
        gaps[path] = Set.new
      else
        gaps.fetch(path) << line
      end
    end
    %w[/usr/lib/swift/libswiftCore.dylib /usr/lib/swift/libswiftsimd.dylib /usr/lib/swift/libswiftAccelerate.dylib].each do |path|
      next unless routes[path] == 'system'
      lib = File.expand_path('../build/bin/libhao.dylib', __dir__)
      found, status = Open3.capture2(binary, lib, path, stdin_data: gaps.fetch(path).to_a.join("\n") + "\n")
      abort "Runtime probe failed for #{path}" unless status.success?
      runtime[path].merge(found.lines.map(&:chomp))
    end
  end
  abort 'Incomplete probe' unless routes.keys == exports.keys
  [routes, gaps, runtime]
end

def bundle_binary(bundle)
  exe = capture('/usr/bin/plutil', '-extract', 'CFBundleExecutable', 'raw', '-o', '-', bundle + '/Info.plist')
  abort "Invalid executable in #{bundle}" unless File.basename(exe) == exe && !['.', '..'].include?(exe)
  File.join(bundle, exe)
end

def imports(app, exports, gaps)
  inner = Dir.glob(app + '/Contents/Resources/ArmBridgeOriginal/*.app')
  app = inner.first if inner.size == 1
  binaries = [bundle_binary(app)] + Dir.glob(app + '/*.dylib') + Dir.glob(app + '/Frameworks/*.dylib')
  Dir.glob(app + '/Frameworks/*.framework').each { |fw| binaries << bundle_binary(fw) }
  sdk = exports.keys.map { |k| [File.basename(k, '.dylib'), k] }.to_h
  hits = {}
  outside = Set.new
  binaries.each do |bin|
    capture('xcrun', 'dyld_info', '-arch', 'arm64', '-imports', bin).each_line do |line|
      match = line.match(/^\s*0x\h+\s+(\S+)\s+(\[weak-import\] )?\(from (.+?)\)/)
      next unless match
      sym, weak, library = match.captures
      path = sdk[library]
      if path && exports[path].include?(sym)
        key = [path, sym]
        hits[key] = hits.fetch(key, true) && !!weak
      else
        outside << [library, sym]
      end
    end
  end
  abort "No readable imports in #{app}" if hits.empty? && outside.empty?
  missing = hits.select { |(path, sym), _| gaps[path].include?(sym) }
  { app: File.basename(app), images: binaries.size, compared: hits.size, outside_scope: outside.size,
    unresolved: missing.map { |(path, sym), weak| { library: path, symbol: sym, weak: weak } } }
end

abort 'Usage: Tools/ipa-coverage.rb OUTPUT_DIR [APP ...]' if ARGV.empty?
out = File.expand_path(ARGV.shift)
host = File.expand_path('../build/bin/ArmBridgeIPA', __dir__)
abort 'Run ./build.sh first' unless File.executable?(host)
host_exports = capture('xcrun', 'dyld_info', '-exports', host).scan(/^\s*0x\h+\s+(\S+)/).flatten.to_set
abort 'Missing IPA host exports' unless host_exports.include?('_hao_ipa_main_bundle')
sdk = capture('xcrun', '--sdk', 'iphoneos', '--show-sdk-path')
exports = sdk_exports(sdk)
routes, gaps, runtime = probe(exports)
rows = exports.map do |path, symbols|
  missing = gaps.fetch(path)
  system_count = symbols.size - missing.size
  missing.subtract(host_exports) unless routes[path] == 'missing'
  host_count = symbols.size - missing.size - system_count
  bound = missing & runtime[path]
  missing.subtract(bound)
  { library: path, route: routes[path], sdk: symbols.size, system: system_count,
    host: host_count, runtime: bound.size, unresolved: missing.size }
end
totals = %i[sdk system host runtime unresolved].map { |key| [key, rows.sum { |r| r[key] }] }.to_h
apps = ARGV.map { |app| imports(File.expand_path(app), exports, gaps) }
report = { sdk: File.basename(sdk), macOS: capture('sw_vers', '-productVersion'),
           scope: 'Link names per image, including re-exports. No ABI, selector or behavior guarantee.',
           totals: totals, libraries: rows, applications: apps }
FileUtils.mkdir_p(out)
File.write(out + '/summary.json', JSON.pretty_generate(report) + "\n")
File.open(out + '/runtime.tsv', 'w') do |io|
  io.puts "library\tsymbol"
  runtime.each { |path, names| names.sort.each { |sym| io.puts "#{path}\t#{sym}" } }
end
File.open(out + '/unresolved.tsv', 'w') do |io|
  io.puts "library\tsymbol"
  gaps.each { |path, names| names.sort.each { |sym| io.puts "#{path}\t#{sym}" } }
end
puts "#{rows.size} images, #{totals.to_json}"
apps.each { |app| puts "#{app[:app]}: #{app[:compared]} in scope, #{app[:unresolved].size} unresolved" }
