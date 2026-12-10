# Offline runner-selection checks. Run the workflow's actual shell steps with
# a synthetic df and verifier; no simulator, signing material, or full disk.
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'yaml'

class TestFlightRoutingTest < Minitest::Test
  JOBS = YAML.load_file(File.expand_path('../.github/workflows/testflight.yml', __dir__)).fetch('jobs')
  LOCAL = 'harness-macos-arm64'
  CLOUD = 'xcode-27'
  RESERVE_KIB = 30 * 1024 * 1024

  def setup
    @tmp = Dir.mktmpdir
    @output = File.join(@tmp, 'out')
    @env = {'PATH' => "#{@tmp}:#{ENV.fetch('PATH')}", 'GITHUB_OUTPUT' => @output,
            'GITHUB_WORKSPACE' => '/synthetic/work', 'RUNNER_TEMP' => '/synthetic/temp'}
    executable('df', <<~'SH')
      #!/bin/sh
      case "$*" in
        '-Pk /synthetic/work') free=$WORK_KIB;;
        '-Pk /synthetic/temp') free=$TEMP_KIB;;
        *) exit 1;;
      esac
      [ "$free" != unreadable ] || exit 1
      printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
      printf 'synthetic 99999999 1000 %s 1%% /\n' "$free"
    SH
  end

  def teardown
    FileUtils.remove_entry(@tmp)
  end

  def executable(name, source)
    path = File.join(@tmp, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, source)
    File.chmod(0o755, path)
  end

  def step(job, id)
    JOBS.fetch(job).fetch('steps').find { |s| s['id'] == id }
  end

  def shell(source, env = {})
    File.write(@output, '')
    log, status = Open3.capture2e(@env.merge(env), 'bash', '-eo', 'pipefail', '-c', source, chdir: @tmp)
    [status.exitstatus, File.read(@output).strip, log]
  end

  def route(work:, temp:, heartbeat: Time.now.to_i)
    rc, output, log = shell(step('macos-runner', 'pick').fetch('run'), 'HEARTBEAT' => heartbeat.to_s)
    assert_equal 0, rc, log
    preferred = output.split('=').last
    return preferred unless preferred == LOCAL
    # Baseline: a fresh heartbeat was enough to start a local Xcode build.
    probe = step('verify', 'space')
    return preferred unless probe
    rc, = shell(probe.fetch('run'), 'WORK_KIB' => work.to_s, 'TEMP_KIB' => temp.to_s)
    rc.zero? ? LOCAL : CLOUD
  end

  def test_fresh_heartbeat_does_not_override_low_disk_on_either_volume
    assert_equal CLOUD, route(work: RESERVE_KIB, temp: RESERVE_KIB - 1)
    assert_equal CLOUD, route(work: 0, temp: RESERVE_KIB)
  end

  def test_unmeasurable_capacity_queues_cloud
    assert_equal CLOUD, route(work: 'unreadable', temp: RESERVE_KIB)
    assert_equal CLOUD, route(work: RESERVE_KIB, temp: 'unknown')
  end

  def test_healthy_mac_at_the_reserve_is_still_used
    assert_equal LOCAL, route(work: RESERVE_KIB, temp: RESERVE_KIB)
  end

  def test_stale_missing_or_future_heartbeat_queues_cloud
    [Time.now.to_i - 151, '', Time.now.to_i + 600].each do |heartbeat|
      assert_equal CLOUD, route(work: RESERVE_KIB, temp: RESERVE_KIB, heartbeat: heartbeat)
    end
  end

  def local_check(message, code, env = {})
    executable('scripts/testflight-verify.sh', "#!/bin/sh\nprintf '%s\\n' \"$DIAGNOSTIC\"\nexit \"$VERIFIER_RC\"\n")
    attempt = step('verify', 'checks')
    assert attempt, 'main runs Xcode directly; it cannot hand a disk-full failure to the cloud'
    shell(attempt.fetch('run'), {'DIAGNOSTIC' => message, 'VERIFIER_RC' => code.to_s}.merge(env))
  end

  def test_only_a_real_pass_can_mark_local_verification_complete
    rc, output, = local_check('Passed', 0)
    assert_equal [0, 'verified=true'], [rc, output]
    rc, output, = local_check('Passed', 0, 'GITHUB_OUTPUT' => @tmp) # directory: cannot record the result
    assert_equal [0, ''], [rc, output], 'an unrecorded pass requires hosted verification'
    rc, output, = local_check('error: XCTAssertEqual failed', 65)
    assert_equal [65, ''], [rc, output]
    rc, output, = local_check('No space left on device', 130)
    assert_equal [130, ''], [rc, output], 'cancellation is not a disk retry'
  end

  def test_an_assertion_is_not_a_disk_retry_even_when_it_mentions_enospc
    ['XCTAssertEqual failed: expected ENOSPC but received no error',
     "error: No space left on device\nExampleTests.swift:42: error: XCTAssertNil failed"].each do |diagnostic|
      rc, output, = local_check(diagnostic, 65)
      assert_equal [65, ''], [rc, output]
    end
  end

  def test_disk_exhaustion_during_verification_declines_without_verifying
    ['error: No space left on device', 'Error: ENOSPC: no space left on device, write',
     'Error Domain=NSPOSIXErrorDomain Code=28',
     'Error Domain=NSCocoaErrorDomain Code=640'].each do |diagnostic|
      rc, output, log = local_check(diagnostic, 65)
      assert_equal [0, ''], [rc, output]
      assert_includes log, diagnostic
    end
  end

  def test_hosted_fallback_is_queued_and_upload_needs_a_real_verification
    local = JOBS.fetch('verify')
    cloud = JOBS['verify-cloud']
    assert cloud, 'main has no hosted verification fallback after the local runner was selected'
    assert_equal LOCAL, local.fetch('runs-on')
    assert_equal CLOUD, cloud.fetch('runs-on')
    assert_equal '${{ steps.checks.outputs.verified }}', local.fetch('outputs').fetch('verified')
    assert_equal true, step('verify', 'space').fetch('continue-on-error')
    checkout = step('verify', 'checkout')
    assert checkout, 'an unsuccessful local checkout must hand off without running Xcode'
    assert_equal true, checkout.fetch('continue-on-error')
    assert_equal "steps.space.outcome == 'success'", checkout.fetch('if')
    assert_equal "steps.checkout.outcome == 'success'", step('verify', 'checks').fetch('if')
    assert_includes cloud.fetch('if'), "needs.verify.result == 'success' && needs.verify.outputs.verified != 'true'"
    assert_includes cloud.fetch('if'), '!cancelled()'
    assert_includes cloud.fetch('steps').last.fetch('run'), 'scripts/testflight-verify.sh'
    upload = JOBS.fetch('upload')
    assert_equal CLOUD, upload.fetch('runs-on')
    assert_includes upload.fetch('needs'), 'verify-cloud'
    assert_includes upload.fetch('if'), "needs.verify.result == 'success' && needs.verify.outputs.verified == 'true'"
    assert_includes upload.fetch('if'), "needs.verify-cloud.result == 'success'"
    assert_includes upload.fetch('if'), "inputs.ci_certificates == 'list'"
    refute_includes upload.fetch('if'), "needs.verify.result == 'skipped'"
  end
end
