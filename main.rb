require 'open3'
require 'pathname'
require 'English'
require 'digest'
require 'fileutils'

# The version the malinskiy/tap formula installed when this was pinned; checksums from the release's checksums.txt.
DEFAULT_MARATHON_CLI_VERSION = '1.0.68'.freeze
DEFAULT_MARATHON_CLI_SHA256 = {
  'universal-apple-darwin' => 'be683879af552da8266625ebfe47e0d3c40fd7b6d166fbd96292ce92303864df',
  'x86_64-unknown-linux-gnu' => '93bf8132638ce4d04148d839beca62528631d47aeb6b6a13cf564b22cf08b077',
  'aarch64-unknown-linux-gnu' => '9ce9a683a8d25c4b1b97120ceac7c85f22f2a5fb7d737b47dd36616d4b1e2293'
}.freeze
PLATFORM_BY_EXTENSION = { '.apk' => 'android', '.ipa' => 'ios', '.app' => 'ios', '.zip' => 'ios' }.freeze

def env_has_key(key)
  !ENV[key].nil? && ENV[key] != '' ? ENV[key] : abort("Missing #{key}.")
end

output_dir = env_has_key('AC_OUTPUT_DIR')
app_path = env_has_key('AC_MARATHON_APP_PATH')
test_app_path = env_has_key('AC_MARATHON_UITEST_RUNNER_APP_PATH')
api_key = env_has_key('AC_MARATHON_API_KEY')
test_name = env_has_key('AC_MARATHON_TEST_NAME')
marathon_base_url = (ENV['AC_MARATHON_BASE_URL'].to_s.empty? ? 'https://github.com/MarathonLabs/marathon-cloud-cli/releases/download' : ENV['AC_MARATHON_BASE_URL']).chomp('/')
cli_version = ENV['AC_MARATHON_CLI_VERSION'].to_s.strip
unless cli_version.empty? || cli_version.match?(/\A\d+\.\d+\.\d+\z/)
  abort "Invalid AC_MARATHON_CLI_VERSION: #{cli_version}. Use the x.y.z format, for example #{DEFAULT_MARATHON_CLI_VERSION}."
end
platform_type = PLATFORM_BY_EXTENSION[File.extname(app_path).downcase] ||
                abort("Unsupported app file: #{app_path}. Use .apk for Android, or .ipa, .app or .zip for iOS.")

# Arguments go to system one by one so run names and paths reach the CLI unchanged, with no shell in between.
def run_command(*command, env: {})
  puts "@@[command] #{command.join(' ')}"
  return if system(env, *command)

  exit_status = $CHILD_STATUS.exitstatus || 1
  if exit_status == 1
    puts 'Marathon Cloud run failed. Tests failed or the CLI reported an error. Check the output above and your Marathon Cloud dashboard.'
  end
  exit exit_status
end

# With no version input, keep using a marathon-cloud already on PATH; a selected version always gets installed.
def prepare_marathon_cli(base_url, selected_version)
  puts 'Preparing Marathon Cloud CLI Tools...'
  if selected_version.empty? && system('which marathon-cloud > /dev/null 2>&1')
    puts 'marathon-cloud is already installed, skipping download.'
    return
  end

  version = selected_version.empty? ? DEFAULT_MARATHON_CLI_VERSION : selected_version
  target = marathon_target
  install_dir = "#{Dir.home}/marathon-cloud/#{version}"
  unless File.exist?("#{install_dir}/marathon-cloud")
    archive_name = "marathon-cloud-v#{version}-#{target}.tar.gz"
    release_url = "#{base_url}/#{version}"
    expected_checksum = version == DEFAULT_MARATHON_CLI_VERSION ? DEFAULT_MARATHON_CLI_SHA256[target] : release_checksum(release_url, archive_name)
    puts "Downloading marathon-cloud #{version} from #{release_url}/#{archive_name}"
    download_and_verify("#{release_url}/#{archive_name}", archive_name, expected_checksum)
    FileUtils.mkdir_p(install_dir)
    install_command = ['tar', '-xzf', archive_name, '--strip-components', '1', '-C', install_dir]
    puts "@@[command] #{install_command.join(' ')}"
    system(*install_command) || abort('Could not extract the marathon-cloud archive.')
    FileUtils.rm_f(archive_name)
  end
  ENV['PATH'] = "#{install_dir}:#{ENV['PATH']}"
end

# Release targets of the CLI: universal on macOS, gnu builds on Linux.
def marathon_target
  return 'universal-apple-darwin' if RUBY_PLATFORM.include?('darwin')

  `uname -m`.strip == 'aarch64' ? 'aarch64-unknown-linux-gnu' : 'x86_64-unknown-linux-gnu'
end

# checksums.txt lines are "<sha256> <file name>"; only an exact file name match counts.
def release_checksum(release_url, archive_name)
  download("#{release_url}/checksums.txt", 'checksums.txt')
  line = File.readlines('checksums.txt').map(&:split).find { |fields| fields[1] == archive_name }
  FileUtils.rm_f('checksums.txt')
  line ? line[0] : abort("No checksum found for #{archive_name} in checksums.txt.")
end

# Install failures abort here instead of going through run_command, which reports exit code 1 as a failed run.
def download(url, file)
  command = ['curl', '-fsSL', '--retry', '3', '-o', file, url]
  puts "@@[command] #{command.join(' ')}"
  system(*command) || abort("Could not download #{url}")
end

def download_and_verify(url, file, expected_checksum)
  download(url, file)
  checksum = Digest::SHA256.file(file).hexdigest
  abort "Checksum mismatch for #{file}: expected #{expected_checksum}, got #{checksum}" unless checksum == expected_checksum
  puts "Checksum verified: #{checksum}"
end

def run_marathon(output_dir, app_path, test_app_path, api_key, test_name, platform_type)
  puts 'Starting Tests on Marathon Cloud...'
  # The key goes only through the environment, so it is neither printed nor visible in the process list.
  run_command('marathon-cloud', 'run', platform_type, '--application', app_path, '--test-application', test_app_path,
              '--name', test_name, '--output', output_dir, env: { 'MARATHON_CLOUD_API_KEY' => api_key })
end

prepare_marathon_cli(marathon_base_url, cli_version)
run_marathon(output_dir, app_path, test_app_path, api_key, test_name, platform_type)
puts 'Marathon finished with success. There are no failed test cases.'
