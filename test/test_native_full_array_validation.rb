# frozen_string_literal: true
require 'minitest/autorun'
require 'tmpdir'
require_relative '../tools/validation_audit/native_full_array_validation'

class NativeFullArrayValidationTest < Minitest::Test
  Native = ValidationAudit::NativeFullArray
  Capture = ValidationAudit::FullArrayCapture

  def setup
    @root = Dir.mktmpdir('native-full-array-test-', '/tmp')
    @session = Native::Session.new
    @calls = []
    @actual_values = [1.0, 2.000001]
    @incomplete = false
    @reference = File.join(@root, 'reference')
    prepare_source(@reference)
  end

  def teardown
    @session.close
    FileUtils.remove_entry(@root)
    # An infrastructure-failure test deliberately leaves its workspace for
    # inspection; remove only that exact test-created path after assertions.
    if File.exist?(@session.workspace)
      LocalEvaluation::BuildSupport.remove_local_temporary_workspace!(@session.workspace, required_prefix: 'local-full-array-validation-')
    end
  end

  def prepare_source(directory)
    FileUtils.mkdir_p(File.join(directory, 'source/common'))
    FileUtils.mkdir_p(File.join(directory, 'source/black-scholes'))
    File.write(File.join(directory, 'source/common/hash.hpp'), 'fixture helper')
    File.write(File.join(directory, 'source/black-scholes/black-scholes.cpp'), 'fixture program')
    File.write(File.join(directory, 'black_scholes'), 'fixture executable')
    File.chmod(0o755, File.join(directory, 'black_scholes'))
  end

  def fake_capture(**args)
    @calls << args
    values = args.fetch(:backend) == 'sequential' ? [1.0, 2.0] : @actual_values
    local = File.join(args.fetch(:workspace), args.fetch(:phase), args.fetch(:id), 'rank-single')
    FileUtils.mkdir_p(local)
    bytes = values.pack('E*')
    path = File.join(local, 'array-0000.f64le')
    File.binwrite(path, bytes)
    object = { 'name' => 'OptionPrices', 'dtype' => 'f64le', 'elements' => 2, 'bytes' => bytes.bytesize,
      'sha256' => Digest::SHA256.hexdigest(bytes), 'fnv1a64' => Capture.fnv(bytes),
      'local_path' => path, 'rank' => 'rank-single' }
    stdout = "Validation: PASSED\n=== RESULTS ===\nName: OptionPrices\nElements: 2\n" \
      "Sample[0]: 1\nHash: #{object.fetch('fnv1a64')}\n=== END RESULTS ===\n"
    observation = { 'id' => args.fetch(:id), 'benchmark' => args.fetch(:benchmark), 'backend' => args.fetch(:backend),
      'args' => args.fetch(:args), 'objects' => [object], 'printed_objects' => Capture.output_objects(stdout),
      'errors' => @incomplete && args.fetch(:backend) != 'sequential' ? ['Cannot read memory'] : [],
      'observation_complete' => !(@incomplete && args.fetch(:backend) != 'sequential') }
    destination = File.join(args.fetch(:evidence), args.fetch(:phase), args.fetch(:id))
    ValidationAudit.save(File.join(destination, 'observation.json'), observation)
    Native::LOG_PARTS.each do |part|
      File.write(File.join(destination, "validation_#{part}.log"), part == 'stdout' ? stdout : "0\n")
    end
    observation
  end

  def check(id = 'black-scholes_fixture_omp_r1')
    directory = File.join(@root, id)
    prepare_source(directory)
    entry = Capture.stub(:capture, method(:fake_capture)) do
      @session.check(id: id, benchmark: 'black-scholes', backend: 'omp',
        executable: File.join(directory, 'black_scholes'), source_root: File.join(directory, 'source'),
        reference_executable: File.join(@reference, 'black_scholes'), reference_source_root: File.join(@reference, 'source'),
        output_dir: directory)
    end
    [entry, directory]
  end

  def test_definition_preserves_piloted_sizes_and_allocation
    assert_nil Native.definition('floydwarshall')
    LocalEvaluation::ShapeValidationCases::ARGUMENTS.each do |benchmark, args|
      next if benchmark == 'floydwarshall'
      definition = Native.definition(benchmark)
      assert_equal args, definition.fetch('args').drop(2)
      assert_equal 'validation', definition.fetch('topology')
      assert_equal 30, definition.fetch('timeout')
    end
  end

  def test_reference_is_reused_and_success_needs_no_bulk_array_copy
    entry, directory = check
    assert entry.fetch('passed')
    assert Native.cache_valid?(directory, entry, benchmark: 'black-scholes', id: 'black-scholes_fixture_omp_r1', passed: true)
    second, = check('black-scholes_fixture_omp_r2')
    assert second.fetch('passed')
    assert_equal 3, @calls.size
    assert_equal 1, @calls.count { |call| call.fetch(:backend) == 'sequential' }
    assert_empty Dir[File.join(directory, 'full-array/failure-arrays/*')]
    assert_equal 'fixture program', File.read(File.join(directory, 'source/black-scholes/black-scholes.cpp'))
    exported = Native.export_files(directory, entry, benchmark: 'black-scholes', id: 'black-scholes_fixture_omp_r1', passed: true)
    assert_equal %w[actual.json comparison.json receipt.json reference.json], exported.map(&:last)
    File.write(File.join(directory, 'full-array/actual.json'), '{}')
    refute Native.cache_valid?(directory, entry, benchmark: 'black-scholes', id: 'black-scholes_fixture_omp_r1', passed: true)
  end

  def test_failure_retains_complete_reference_and_actual_bytes
    @actual_values = [1.0, 25.5]
    entry, directory = check
    refute entry.fetch('passed')
    assert entry.fetch('sparse_comparison').first
    assert_equal 1, entry.fetch('arrays').first.fetch('mismatches')
    assert_equal 2, Dir[File.join(directory, 'full-array/failure-arrays/*.json')].size
    assert Native.cache_valid?(directory, entry, benchmark: 'black-scholes', id: 'black-scholes_fixture_omp_r1', passed: false)
    exported = Native.export_files(directory, entry, benchmark: 'black-scholes', id: 'black-scholes_fixture_omp_r1', passed: false)
    assert_equal 6, exported.size
    assert exported.all? { |_path, name| name.end_with?('.json') }
  end

  def test_observer_gap_remains_infrastructure_and_retains_review_evidence
    @incomplete = true
    assert_raises(LocalEvaluation::InfrastructureError) { check }
    id = 'black-scholes_fixture_omp_r1'
    directory = File.join(@root, id)
    error = JSON.parse(File.read(File.join(directory, 'full_array_infrastructure_error.json')))
    assert_nil error.fetch('scientific_verdict')
    assert_equal @session.workspace, error.fetch('local_workspace')
    assert File.file?(File.join(directory, 'full-array-incomplete/native-full-array', id, 'observation.json'))
    refute File.exist?(File.join(directory, 'full-array/receipt.json'))
    @session.close
    assert File.directory?(@session.workspace)
  end

  def test_successful_cache_is_bound_to_the_original_executable
    entry, directory = check
    File.write(File.join(directory, 'black_scholes'), 'different executable')
    refute Native.cache_valid?(directory, entry, benchmark: 'black-scholes', id: 'black-scholes_fixture_omp_r1', passed: true)
  end

  def test_reviewed_additive_observer_update_reuses_only_unaffected_methods
    old = Native::PRE_STREAMED_OPTIONS_METHOD
    assert Native.compatible_methods?(old, binary_sha256: 'unaffected')
    refute Native.compatible_methods?(old, binary_sha256: '82bcac98d064d0427fb90ffd229fc4a03796fa39fd329e38c40e9173366f1873')
    old.each_key do |name|
      refute Native.compatible_methods?(old.merge(name => 'unknown'), binary_sha256: 'unaffected')
    end
    assert Native.compatible_methods?(Native.methods, binary_sha256: '82bcac98d064d0427fb90ffd229fc4a03796fa39fd329e38c40e9173366f1873')
  end

  def test_halo_slab_addition_preserves_both_known_prior_receipts_only
    binary = '1c347e084b6c9f2ba1a11e8e1b5fab659d4d26a2915184c817576e3b4efdbf24'
    [Native::PRE_STREAMED_OPTIONS_METHOD, Native::PRE_STREAMED_HALO_SLABS_METHOD].each do |old|
      assert Native.compatible_methods?(old, binary_sha256: 'unaffected')
      refute Native.compatible_methods?(old, binary_sha256: binary)
      old.each_key do |name|
        refute Native.compatible_methods?(old.merge(name => 'unknown'), binary_sha256: 'unaffected')
      end
    end
    assert Native.compatible_methods?(Native::PRE_STREAMED_HALO_SLABS_METHOD,
      binary_sha256: '82bcac98d064d0427fb90ffd229fc4a03796fa39fd329e38c40e9173366f1873')
    assert Native.compatible_methods?(Native.methods, binary_sha256: binary)
  end

  def test_hybrid_option_addition_preserves_known_receipts_but_not_new_binary
    binary = '4924109e91d77d89df39a93eaf034d2ea2cff368fcc8a9545e5d98b9be88aec6'
    [Native::PRE_STREAMED_OPTIONS_METHOD, Native::PRE_STREAMED_HALO_SLABS_METHOD,
     Native::PRE_REGISTER_COUNT_OPTIONS_METHOD].each do |old|
      assert Native.compatible_methods?(old, binary_sha256: 'unaffected')
      refute Native.compatible_methods?(old, binary_sha256: binary)
      old.each_key do |name|
        refute Native.compatible_methods?(old.merge(name => 'unknown'), binary_sha256: 'unaffected')
      end
    end
    assert Native.compatible_methods?(Native.methods, binary_sha256: binary)
    assert Native.compatible_methods?(Native::PRE_REGISTER_COUNT_OPTIONS_METHOD,
      binary_sha256: '1c347e084b6c9f2ba1a11e8e1b5fab659d4d26a2915184c817576e3b4efdbf24')
    assert Native.compatible_methods?(Native::PRE_REGISTER_COUNT_OPTIONS_METHOD,
      binary_sha256: '82bcac98d064d0427fb90ffd229fc4a03796fa39fd329e38c40e9173366f1873')
  end

  def test_new_helper_adapters_retain_the_exact_prior_method_without_relabelling
    old = Native::PRE_GPT62_HELPERS_METHOD
    %w[unaffected 4924109e91d77d89df39a93eaf034d2ea2cff368fcc8a9545e5d98b9be88aec6
      18c2408c56bf7da904ce2ad2698f755e520e83fac2075cd2ed9396c2bfad3f26].each do |binary|
      assert Native.compatible_methods?(old, binary_sha256: binary)
    end
    old.each_key do |name|
      refute Native.compatible_methods?(old.merge(name => 'unknown'), binary_sha256: 'unaffected')
    end
    %w[b0025eff23674c676c830864778aa22465b1cca6a1542ba27f1724d34374e92d
      51d45668ef725bf440bac2882f134bfaa461c9fd88c155d83445dd220b9f245c].each do |binary|
      [Native::PRE_STREAMED_OPTIONS_METHOD, Native::PRE_STREAMED_HALO_SLABS_METHOD,
       Native::PRE_REGISTER_COUNT_OPTIONS_METHOD, old].each do |method|
        refute Native.compatible_methods?(method, binary_sha256: binary)
      end
      assert Native.compatible_methods?(Native.methods, binary_sha256: binary)
    end
  end

  def test_root_stream_additions_reuse_exact_previous_receipts_for_unaffected_binaries
    old = Native::PRE_ROOT_STREAMS_METHOD
    %w[unaffected b0025eff23674c676c830864778aa22465b1cca6a1542ba27f1724d34374e92d
      51d45668ef725bf440bac2882f134bfaa461c9fd88c155d83445dd220b9f245c].each do |binary|
      assert Native.compatible_methods?(old, binary_sha256: binary)
    end
    old.each_key do |name|
      refute Native.compatible_methods?(old.merge(name => 'unknown'), binary_sha256: 'unaffected')
    end
    %w[5b471ff955d3c774a1adc312adad47f0b6aa68b7bad2b5208047920dd16f44ed
      dc81d125d0757eb30e806f30a1fe2ea22e5ec67f93f1e4d270c2acfd111fc5ff
      3852a7656f9bebb362f08e15fa4beafd1548b0bf476756cac02a02883b4fda25].each do |binary|
      [Native::PRE_STREAMED_OPTIONS_METHOD, Native::PRE_STREAMED_HALO_SLABS_METHOD,
       Native::PRE_REGISTER_COUNT_OPTIONS_METHOD, Native::PRE_GPT62_HELPERS_METHOD, old].each do |method|
        refute Native.compatible_methods?(method, binary_sha256: binary)
      end
      assert Native.compatible_methods?(Native.methods, binary_sha256: binary)
    end
  end

  def test_ember_row_adapter_reuses_only_exact_previous_unaffected_receipts
    old = Native::PRE_EMBER_ROOT_ROWS_METHOD
    %w[unaffected 5b471ff955d3c774a1adc312adad47f0b6aa68b7bad2b5208047920dd16f44ed
      dc81d125d0757eb30e806f30a1fe2ea22e5ec67f93f1e4d270c2acfd111fc5ff].each do |binary|
      assert Native.compatible_methods?(old, binary_sha256: binary)
    end
    old.each_key do |name|
      refute Native.compatible_methods?(old.merge(name => 'unknown'), binary_sha256: 'unaffected')
    end
    binary = 'a261b7a2ef267cd574a344ca666c78ed391103d852318a2105bd6b8cd628a074'
    [Native::PRE_STREAMED_OPTIONS_METHOD, Native::PRE_STREAMED_HALO_SLABS_METHOD,
      Native::PRE_REGISTER_COUNT_OPTIONS_METHOD, Native::PRE_GPT62_HELPERS_METHOD,
      Native::PRE_ROOT_STREAMS_METHOD, old].each do |method|
      refute Native.compatible_methods?(method, binary_sha256: binary)
    end
    assert Native.compatible_methods?(Native.methods, binary_sha256: binary)
  end

  def test_span_adapter_reuses_only_known_receipts_for_unaffected_programs
    old = Native::PRE_ASTRA_RANGE_METHOD
    binary = '8c04e2ab888d1ce3538eed0f1d3697c4156d6525645d23221077a27556149080'
    helper = 'e19a9c615365d0a3c67e980a3b2bfe2d21c3a3ecd806a47e55441a86758130ad'
    assert Native.compatible_methods?(old, binary_sha256: 'unaffected',
      helper_sha256: ValidationAudit::FullArrayAdapters::CANONICAL_HELPER)
    old.each_key do |name|
      refute Native.compatible_methods?(old.merge(name => 'changed'), binary_sha256: 'unaffected')
    end
    [old, Native::PRE_EMBER_CORRECTED_CHOLESKY_METHOD, Native::PRE_STREAMED_OPTIONS_METHOD].each do |method|
      refute Native.compatible_methods?(method, binary_sha256: binary)
      refute Native.compatible_methods?(method, binary_sha256: 'rebuilt', helper_sha256: helper)
    end
    assert Native.compatible_methods?(Native.methods, binary_sha256: binary, helper_sha256: helper)
  end

  def test_corrected_ember_adapter_preserves_original_and_unaffected_observations
    old = Native::PRE_EMBER_CORRECTED_CHOLESKY_METHOD
    %w[unaffected a261b7a2ef267cd574a344ca666c78ed391103d852318a2105bd6b8cd628a074
      5b471ff955d3c774a1adc312adad47f0b6aa68b7bad2b5208047920dd16f44ed].each do |binary|
      assert Native.compatible_methods?(old, binary_sha256: binary)
    end
    old.each_key do |name|
      refute Native.compatible_methods?(old.merge(name => 'unknown'), binary_sha256: 'unaffected')
    end
    binary = '8825960477b990be9216e39a7befb1daeb09f480d0dbd173ebeb4289f2320b2f'
    [Native::PRE_STREAMED_OPTIONS_METHOD, Native::PRE_STREAMED_HALO_SLABS_METHOD,
      Native::PRE_REGISTER_COUNT_OPTIONS_METHOD, Native::PRE_GPT62_HELPERS_METHOD,
      Native::PRE_ROOT_STREAMS_METHOD, Native::PRE_EMBER_ROOT_ROWS_METHOD, old].each do |method|
      refute Native.compatible_methods?(method, binary_sha256: binary)
    end
    assert Native.compatible_methods?(Native.methods, binary_sha256: binary)
  end
end
