# frozen_string_literal: true

# ─── Coverage (must start before loading main.rb) ─────────────────────────────
unless defined?(Coverage) && Coverage.running?
  require 'coverage'
  Coverage.start
end

# ─── Dependencies ─────────────────────────────────────────────────────────────
require 'rspec'
require 'rspec/core/formatters/base_formatter'
require 'open3'
require 'fileutils'
require 'tmpdir'
require 'stringio'

MAIN_RB      = File.expand_path('../main.rb', __dir__)
PROJECT_ROOT = File.dirname(MAIN_RB)

require MAIN_RB

# ─── Custom Formatter ─────────────────────────────────────────────────────────
class ReadableFormatter < RSpec::Core::Formatters::BaseFormatter
  RSpec::Core::Formatters.register(
    self,
    :example_group_started,
    :example_group_finished,
    :example_passed,
    :example_failed,
    :example_pending,
    :dump_summary
  )

  PASS  = "\e[32;1m[ PASS ]\e[0m"
  FAIL  = "\e[31;1m[ FAIL ]\e[0m"
  ERROR = "\e[31;1m[ERROR ]\e[0m"
  SKIP  = "\e[33;1m[ SKIP ]\e[0m"

  DIVIDER     = "\e[90m#{'─' * 72}\e[0m"
  DIVIDER_FAT = "\e[90m#{'═' * 72}\e[0m"

  def initialize(output)
    super
    @depth    = 0
    @failures = []
    @counts   = { passed: 0, failed: 0, pending: 0 }
  end

  # Top-level describe groups cycle through distinct colors
  GROUP_COLORS = [
    "\e[34;1m",  # bold blue
    "\e[35;1m",  # bold magenta
    "\e[36;1m",  # bold cyan
    "\e[33;1m",  # bold yellow
  ].freeze

  def example_group_started(notification)
    group = notification.group
    if group.parent_groups.size <= 1
      output.puts if @depth.zero?
      color = GROUP_COLORS[@depth % GROUP_COLORS.size]
      output.puts "  #{color}#{group.description}\e[0m"
    else
      output.puts "    #{'  ' * (@depth - 1)}\e[90m▸ \e[0m\e[37m#{group.description}\e[0m"
    end
    @depth += 1
  end

  def example_group_finished(_notification)
    @depth -= 1 if @depth > 0
  end

  def example_passed(notification)
    @counts[:passed] += 1
    print_example(PASS, notification.example)
  end

  def example_failed(notification)
    @counts[:failed] += 1
    ex    = notification.example
    exc   = ex.execution_result.exception
    badge = exc.is_a?(RSpec::Expectations::ExpectationNotMetError) ? FAIL : ERROR
    print_example(badge, ex)
    @failures << notification
  end

  def example_pending(notification)
    @counts[:pending] += 1
    ex = notification.example
    output.puts "    #{'  ' * [0, @depth - 1].max}#{SKIP}  #{ex.description}"
  end

  def dump_summary(notification)
    output.puts
    output.puts DIVIDER_FAT

    unless @failures.empty?
      output.puts "\n  \e[1;31mFailures:\e[0m\n"
      @failures.each_with_index do |n, i|
        ex  = n.example
        exc = ex.execution_result.exception
        output.puts "  \e[1m#{i + 1}) #{ex.full_description}\e[0m"
        exc.message.lines.first(6).each do |line|
          output.puts "     \e[31m#{line.rstrip}\e[0m"
        end
        output.puts "     \e[90m# #{ex.location}\e[0m"
        output.puts
      end
      output.puts DIVIDER
    end

    t   = notification.examples.size
    p   = @counts[:passed]
    f   = @counts[:failed]
    s   = @counts[:pending]
    sec = format('%.3fs', notification.duration)

    parts = ["\e[32m#{p} passed\e[0m"]
    parts << "\e[31m#{f} failed\e[0m"  if f > 0
    parts << "\e[33m#{s} pending\e[0m" if s > 0

    overall = f.zero? ? "\e[32;1m✔  All #{t} tests passed\e[0m" : "\e[31;1m✖  #{f} of #{t} tests failed\e[0m"
    output.puts "\n  #{overall}"
    output.puts "  #{parts.join('  |  ')}  \e[90m(#{sec})\e[0m"
    output.puts DIVIDER_FAT
  end

  private

  def print_example(badge, example)
    indent = '  ' * [0, @depth - 1].max
    time   = format('%.3fs', example.execution_result.run_time)
    output.puts "    #{indent}#{badge}  #{example.description}  \e[90m(#{time})\e[0m"
  end
end

# ─── Helpers ──────────────────────────────────────────────────────────────────

STEP_ENV_KEYS = %w[
  AC_PLATFORM_TYPE
  AC_OUTPUT_DIR
  AC_MARATHON_APP_PATH
  AC_MARATHON_UITEST_RUNNER_APP_PATH
  AC_MARATHON_API_KEY
  AC_MARATHON_TEST_NAME
  AC_MARATHON_BASE_URL
].freeze

# Run main.rb in a subprocess with given ENV hash.
# Unset keys by passing nil as value.
def run_main(env = {})
  clean_env = STEP_ENV_KEYS.to_h { |k| [k, nil] }.merge(env)
  # Keep nil values: Open3.capture3 treats a nil value as "unset this variable
  # in the child", which is what isolates the missing-variable tests from the
  # ambient environment.
  Open3.capture3(clean_env, "ruby #{MAIN_RB}")
end

# Make the next stubbed `system` call leave $? with the given exit status,
# by running a shell builtin instead of the real command.
def stub_failing_system(status)
  allow(self).to receive(:system).and_wrap_original { |original, *_args| original.call("exit #{status}") }
end

# ─── Tests ────────────────────────────────────────────────────────────────────

RSpec.describe 'main.rb loading' do
  it 'does not execute the step when required' do
    _out, err, status = Open3.capture3(
      STEP_ENV_KEYS.to_h { |k| [k, nil] },
      'ruby', '-e', "require #{MAIN_RB.dump}; puts defined?(run_marathon)"
    )
    expect(status.exitstatus).to eq(0)
    expect(err).not_to include('Missing')
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#env_has_key' do
  around do |example|
    old = ENV['_TEST_VAR']
    example.run
    ENV['_TEST_VAR'] = old
  end

  before { allow($stderr).to receive(:write) }

  it 'returns the value when the key is set' do
    ENV['_TEST_VAR'] = 'hello'
    expect(env_has_key('_TEST_VAR')).to eq('hello')
  end

  it 'aborts with "Missing <key>." when the key is missing' do
    ENV.delete('_TEST_VAR')
    expect { env_has_key('_TEST_VAR') }.to raise_error(SystemExit) { |e|
      expect(e.status).to eq(1)
      expect(e.message).to eq('Missing _TEST_VAR.')
    }
  end

  it 'aborts with "Missing <key>." when the value is an empty string' do
    ENV['_TEST_VAR'] = ''
    expect { env_has_key('_TEST_VAR') }.to raise_error(SystemExit, 'Missing _TEST_VAR.')
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#run_command' do
  before { allow($stdout).to receive(:puts) }

  it 'echoes the command and returns when it succeeds' do
    allow(self).to receive(:system).with('marathon-cloud --version').and_return(true)
    expect { run_command('marathon-cloud --version') }.not_to raise_error
    expect($stdout).to have_received(:puts).with('@@[command] marathon-cloud --version')
  end

  it 'passes an empty command through unchanged' do
    allow(self).to receive(:system).with('').and_return(true)
    expect { run_command('') }.not_to raise_error
    expect($stdout).to have_received(:puts).with('@@[command] ')
  end

  it 'exits with status 1 and reports failed tests when the command exits 1' do
    stub_failing_system(1)
    expect { run_command('marathon-cloud run android') }.to raise_error(SystemExit) { |e|
      expect(e.status).to eq(1)
    }
    expect($stdout).to have_received(:puts)
      .with('Marathon has failed test cases! Please check your Marathon Cloud dashboard.')
  end

  it 'exits with the command status and no failed-tests message for other codes' do
    stub_failing_system(2)
    expect { run_command('marathon-cloud run android') }.to raise_error(SystemExit) { |e|
      expect(e.status).to eq(2)
    }
    expect($stdout).not_to have_received(:puts)
      .with('Marathon has failed test cases! Please check your Marathon Cloud dashboard.')
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#prepare_marathon_cli' do
  let(:tmpdir)      { Dir.mktmpdir('marathon_cli_test') }
  let(:target)      { 'x86_64-unknown-linux-gnu' }
  let(:install_dir) { File.join(tmpdir, 'marathon-cloud', MARATHON_CLI_VERSION) }
  let(:archive)     { "marathon-cloud-v#{MARATHON_CLI_VERSION}-#{target}.tar.gz" }
  let(:which_cmd)   { 'which marathon-cloud > /dev/null 2>&1' }
  let(:tar_cmd)     { "tar -xzf #{archive} --strip-components 1 -C #{install_dir}" }

  around do |example|
    old_path = ENV['PATH']
    Dir.chdir(tmpdir) { example.run }
    ENV['PATH'] = old_path
    FileUtils.rm_rf(tmpdir)
  end

  before do
    allow($stdout).to receive(:puts)
    allow($stderr).to receive(:write)
    allow(Dir).to receive(:home).and_return(tmpdir)
    allow(self).to receive(:marathon_target).and_return(target)
    allow(self).to receive(:download_and_verify)
  end

  it 'skips the download when marathon-cloud is already on PATH' do
    allow(self).to receive(:system).with(which_cmd).and_return(true)
    old_path = ENV['PATH']
    prepare_marathon_cli('https://example.invalid/download')
    expect(self).not_to have_received(:download_and_verify)
    expect(ENV['PATH']).to eq(old_path)
  end

  it 'reuses a previously installed CLI and prepends it to PATH' do
    FileUtils.mkdir_p(install_dir)
    FileUtils.touch(File.join(install_dir, 'marathon-cloud'))
    allow(self).to receive(:system).with(which_cmd).and_return(false)
    prepare_marathon_cli('https://example.invalid/download')
    expect(self).not_to have_received(:download_and_verify)
    expect(ENV['PATH']).to start_with("#{install_dir}:")
  end

  it 'downloads, verifies and extracts the pinned CLI when it is missing' do
    allow(self).to receive(:system).with(which_cmd).and_return(false)
    allow(self).to receive(:system).with(tar_cmd).and_return(true)
    prepare_marathon_cli('https://example.invalid/download')
    expect(self).to have_received(:download_and_verify).with(
      "https://example.invalid/download/#{MARATHON_CLI_VERSION}/#{archive}",
      archive,
      MARATHON_CLI_SHA256[target]
    )
    expect(self).to have_received(:system).with(tar_cmd)
    expect(File.directory?(install_dir)).to be(true)
    expect(ENV['PATH']).to start_with("#{install_dir}:")
  end

  it 'composes a host-less URL when the base URL is empty' do
    allow(self).to receive(:system).with(which_cmd).and_return(false)
    allow(self).to receive(:system).with(tar_cmd).and_return(true)
    prepare_marathon_cli('')
    expect(self).to have_received(:download_and_verify)
      .with("/#{MARATHON_CLI_VERSION}/#{archive}", archive, MARATHON_CLI_SHA256[target])
  end

  it 'composes a host-less URL when the base URL is nil' do
    allow(self).to receive(:system).with(which_cmd).and_return(false)
    allow(self).to receive(:system).with(tar_cmd).and_return(true)
    prepare_marathon_cli(nil)
    expect(self).to have_received(:download_and_verify)
      .with("/#{MARATHON_CLI_VERSION}/#{archive}", archive, MARATHON_CLI_SHA256[target])
  end

  it 'aborts when the archive cannot be extracted' do
    allow(self).to receive(:system).with(which_cmd).and_return(false)
    allow(self).to receive(:system).with(tar_cmd).and_return(false)
    expect { prepare_marathon_cli('https://example.invalid/download') }
      .to raise_error(SystemExit, 'Could not extract the marathon-cloud archive.')
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#run_marathon' do
  let(:args) { ['/out', '/app/App.ipa', '/app/Runner.ipa', 'secret-key', 'nightly'] }

  def expected_command(platform_type, output_dir, app_path, test_app_path, api_key, test_name)
    "marathon-cloud run #{platform_type} --application #{app_path} --test-application #{test_app_path} " \
      "--name #{test_name} --api-key #{api_key} --output #{output_dir}"
  end

  before do
    allow($stdout).to receive(:puts)
    allow(self).to receive(:run_command)
  end

  it "runs the ios command for the 'ObjectiveCSwift' platform" do
    run_marathon(*args, 'ObjectiveCSwift')
    expect(self).to have_received(:run_command).with(expected_command('ios', *args))
  end

  it 'runs the android command for any other platform' do
    run_marathon(*args, 'JavaKotlin')
    expect(self).to have_received(:run_command).with(expected_command('android', *args))
  end

  it 'falls back to android when the platform is nil' do
    run_marathon(*args, nil)
    expect(self).to have_received(:run_command).with(expected_command('android', *args))
  end

  it 'falls back to android when the platform is empty' do
    run_marathon(*args, '')
    expect(self).to have_received(:run_command).with(expected_command('android', *args))
  end

  it 'leaves blank flag values when the inputs are empty' do
    run_marathon('', '', '', '', '', '')
    expect(self).to have_received(:run_command).with(expected_command('android', '', '', '', '', ''))
  end

  it 'exits with the marathon-cloud status when the run fails' do
    allow(self).to receive(:run_command).and_call_original
    stub_failing_system(1)
    expect { run_marathon(*args, 'ObjectiveCSwift') }.to raise_error(SystemExit) { |e|
      expect(e.status).to eq(1)
    }
    expect($stdout).to have_received(:puts).with("@@[command] #{expected_command('ios', *args)}")
  end
end

# ─────────────────────────────────────────────────────────────────────────────

# AC_PLATFORM_TYPE is optional: main.rb reads it without env_has_key and falls
# back to android. Missing or empty values must not stop the step; the first
# required input (AC_OUTPUT_DIR, left unset here) is what aborts the run, so no
# download or marathon-cloud run is ever reached.
RSpec.describe 'ENV validation' do
  shared_examples 'an unvalidated platform' do |env|
    it 'exits non-zero on the first required input, not on AC_PLATFORM_TYPE' do
      _out, err, status = run_main(env)
      expect(status.exitstatus).not_to eq(0)
      expect(err).to include('Missing AC_OUTPUT_DIR.')
      expect(err).not_to include('AC_PLATFORM_TYPE')
    end
  end

  context 'AC_PLATFORM_TYPE is missing' do
    include_examples 'an unvalidated platform', {}
  end

  context 'AC_PLATFORM_TYPE is empty string' do
    include_examples 'an unvalidated platform', { 'AC_PLATFORM_TYPE' => '' }
  end

  context 'AC_PLATFORM_TYPE is set' do
    include_examples 'an unvalidated platform', { 'AC_PLATFORM_TYPE' => 'ObjectiveCSwift' }
  end
end

# ─── Coverage Report ──────────────────────────────────────────────────────────
def print_coverage_report
  return unless defined?(Coverage) && Coverage.running?

  result = begin
    Coverage.result(stop: false, clear: false)
  rescue ArgumentError
    Coverage.result
  end

  main_path = result.keys.find { |p| p&.end_with?('main.rb') }
  return puts("\nCoverage: main.rb not found in results") unless main_path

  data      = result[main_path]
  lines     = data.each_with_index.reject { |c, _| c.nil? }
  total     = lines.size
  covered   = lines.count { |c, _| c.to_i > 0 }
  pct       = total.positive? ? (covered * 100.0 / total).round(1) : 100.0
  uncovered = lines.select { |c, _| c.to_i == 0 }.map { |_, i| i + 1 }

  color = pct == 100 ? "\e[32;1m" : pct >= 80 ? "\e[33m" : "\e[31m"
  bar_filled = (pct / 5).round
  bar = "\e[32m" + '█' * bar_filled + "\e[90m" + '░' * (20 - bar_filled) + "\e[0m"

  puts "\n\e[90m#{'═' * 72}\e[0m"
  puts '  Coverage Report'
  puts "\e[90m#{'─' * 72}\e[0m"
  puts "  main.rb  #{bar}  #{color}#{pct}%\e[0m  (#{covered}/#{total} lines)"
  if uncovered.any? && uncovered.size <= 20
    puts "  Uncovered lines: \e[90m#{uncovered.join(', ')}\e[0m"
  elsif uncovered.any?
    puts "  Uncovered lines: \e[90m#{uncovered.first(15).join(', ')} … (+#{uncovered.size - 15} more)\e[0m"
  end
  puts "\e[90m#{'═' * 72}\e[0m"
end

# ─── Runner ───────────────────────────────────────────────────────────────────
if __FILE__ == $PROGRAM_NAME
  RSpec.configure do |config|
    config.add_formatter ReadableFormatter
    config.color        = true
    config.order        = :defined
  end

  exit_code = RSpec::Core::Runner.run(['--order', 'defined'])
  print_coverage_report
  exit exit_code
end
