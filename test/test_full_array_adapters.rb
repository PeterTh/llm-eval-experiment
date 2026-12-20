# frozen_string_literal: true
require 'minitest/autorun'
require 'tmpdir'
require_relative '../tools/validation_audit/full_array_adapters'

class FullArrayAdaptersTest < Minitest::Test
  ADAPTER = ValidationAudit::FullArrayAdapters
  def binding(helper, binary = 'unlisted')
    { 'binary_sha256' => binary, 'source_files' => { 'common/results_output.hpp' => { 'sha256' => helper } } }
  end

  def test_canonical_symbols_do_not_accept_worker_clones
    symbol = ADAPTER::CANONICAL.keys.first
    result = ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER), [symbol, symbol + '._omp_fn.0'], args: [])
    assert_equal 1, result.size
    assert_equal 'vector', result.first.fetch('abi')
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER), [symbol + '.isra.0'], args: []) }
  end

  def test_reviewed_helpers_use_only_their_specific_abi
    ADAPTER::HELPERS.each do |helper, symbols|
      symbols.each do |symbol, abi|
        result = ADAPTER.entries(binding(helper), [symbol], args: [])
        assert_equal abi, result.first.fetch('abi')
      end
    end
    assert_raises(RuntimeError) { ADAPTER.entries(binding('unknown'), ADAPTER::CANONICAL.keys, args: []) }
  end

  def test_range_helper_accepts_only_the_reviewed_double_span
    helper = 'e19a9c615365d0a3c67e980a3b2bfe2d21c3a3ecd806a47e55441a86758130ad'
    symbol = '_Z19print_results_rangeISt4spanIKdLm18446744073709551615EEEvRKT_PKc'
    entry = ADAPTER.entries(binding(helper), [symbol], args: []).fetch(0)
    assert_equal ['span_reference', 'f64le', 8], entry.values_at('abi', 'dtype', 'width')
    [symbol.sub('IKd', 'IKf'), symbol + '.isra.0', ADAPTER::CANONICAL.keys.first].each do |other|
      assert_raises(RuntimeError) { ADAPTER.entries(binding(helper), [other], args: []) }
    end
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER), [symbol], args: []) }
  end

  def test_binary_specific_offsets_require_exact_binary_and_helper
    binary, spec = ADAPTER::BINARIES.first
    result = ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), ['main'], args: [])
    assert_equal spec.fetch('location'), result.first.fetch('location')
    assert_raises(RuntimeError) { ADAPTER.entries(binding('changed', binary), ['main'], args: []) }
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, 'other'), ['main'], args: []) }
  end

  def test_streamed_grid_requires_the_inspected_shape
    binary, = ADAPTER::BINARIES.find { |_, spec| spec['assembly'] }
    args = %w[-v -r -x 65 -y 61 -z 67 -i 21]
    assert_equal 'frame_vector', ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), ['main'], args: args).first.fetch('abi')
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), ['main'], args: args.map { |a| a == '67' ? '68' : a }) }
  end

  def test_streamed_options_require_the_exact_binary_helper_and_shape
    binary, spec = ADAPTER::BINARIES.find { |_, value| value['assembly'] == 'black_scholes_contiguous_rank_blocks' }
    args = %w[-v -r -n 10003]
    result = ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), [spec.fetch('location')], args: args)
    assert_equal 'vector', result.first.fetch('abi')
    assert_equal 'OptionPricesBlock', result.first.fetch('name')
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), [], args: %w[-v -r -n 10000]) }
    assert_raises(RuntimeError) { ADAPTER.entries(binding('changed', binary), [], args: args) }
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, 'other'), [spec.fetch('location')], args: args) }
  end

  def test_halo_slab_adapter_is_pinned_to_odd_iteration_shape_and_binary
    binary, = ADAPTER::BINARIES.find { |_, spec| spec['assembly'] == 'stencil_rank_slabs_with_halos' }
    args = %w[-v -r -x 65 -y 61 -z 67 -i 21]
    entry = ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), ['main'], args: args).first
    assert_equal 'main+0xc45', entry.fetch('location')
    assert_equal(-0xf0, entry.fetch('frame_offset'))
    assert_equal 'GridSlabWithHalos', entry.fetch('name')
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), ['main'], args: args[0...-1] + ['20']) }
    assert_raises(RuntimeError) { ADAPTER.entries(binding('changed', binary), ['main'], args: args) }
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, 'changed'), ['main'], args: args) }
  end

  def test_hybrid_streamed_options_require_exact_binary_helper_and_shape
    binary = '4924109e91d77d89df39a93eaf034d2ea2cff368fcc8a9545e5d98b9be88aec6'
    spec = ADAPTER::BINARIES.fetch(binary)
    args = %w[-v -r -n 10003]
    entry = ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), [spec.fetch('location')], args: args).first
    assert_equal '_Z14collectResultsiimmPKdP14ResultsSummaryRSt5arrayIdLm10EE', entry.fetch('location')
    assert_equal 'register_count', entry.fetch('abi')
    assert_equal 'r8', entry.fetch('start_register')
    assert_equal 'rdx', entry.fetch('count_register')
    assert_equal 'black_scholes_hybrid_rank_blocks', entry.fetch('assembly')
    assert_equal 'f30f1efa', entry.fetch('instruction_hex')
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), [], args: %w[-v -r -n 10000]) }
    assert_raises(RuntimeError) { ADAPTER.entries(binding('changed', binary), [], args: args) }
    assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, 'other'), [spec.fetch('location')], args: args) }
  end

  def test_nvcc_identity_normalizes_only_reviewed_temporary_pid_bytes
    prefix, suffix = 'tmpxft_', "_00000000-6_black_scholes.cudafe1.cpp\0"
    bytes = "header\0#{prefix}00001234#{suffix}tail".b
    profile = { 'bytes' => bytes.bytesize, 'filename_offset' => 7, 'prefix' => prefix, 'suffix' => suffix }
    expected = ADAPTER.normalized_nvcc_pid_digest(bytes, profile)
    assert_equal Digest::SHA256.hexdigest(bytes.sub('00001234', '00000000')), expected
    assert_equal expected, ADAPTER.normalized_nvcc_pid_digest(bytes.sub('00001234', 'ffffffff'), profile)
    assert_equal "header\0#{prefix}00001234#{suffix}tail".b, bytes
    assert_nil ADAPTER.normalized_nvcc_pid_digest(bytes + 'x', profile)
    assert_nil ADAPTER.normalized_nvcc_pid_digest(bytes.sub('00001234', '0000g234'), profile)
    assert_nil ADAPTER.normalized_nvcc_pid_digest(bytes.sub('cudafe1', 'cudafe2'), profile)
    (0...bytes.bytesize).each do |index|
      next if (14...22).cover?(index)
      changed = bytes.dup
      changed.setbyte(index, changed.getbyte(index) ^ 1)
      refute_equal expected, ADAPTER.normalized_nvcc_pid_digest(changed, profile), "unreviewed byte #{index} was ignored"
    end
  end

  def test_inlined_mpi_streams_require_their_own_helper_binary_and_shape
    binaries = %w[b0025eff23674c676c830864778aa22465b1cca6a1542ba27f1724d34374e92d
      51d45668ef725bf440bac2882f134bfaa461c9fd88c155d83445dd220b9f245c]
    binaries.each do |binary|
      spec = ADAPTER::BINARIES.fetch(binary)
      helper = spec.fetch('helper_sha256')
      args = %w[-v -r -n 10003]
      entry = ADAPTER.entries(binding(helper, binary), [], args: args).first
      assert_equal spec.merge('dtype' => 'f64le', 'width' => 8), entry
      assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), [], args: args) }
      assert_raises(RuntimeError) { ADAPTER.entries(binding(helper, 'other'), [spec.fetch('location')], args: args) }
      assert_raises(RuntimeError) { ADAPTER.entries(binding(helper, binary), [], args: %w[-v -r -n 10000]) }
      other = ADAPTER::BINARIES.fetch((binaries - [binary]).first).fetch('helper_sha256')
      assert_raises(RuntimeError) { ADAPTER.entries(binding(other, binary), [], args: args) }
    end
    assert_equal 'frame_pointer_count', ADAPTER::BINARIES.fetch(binaries.first).fetch('abi')
    assert_equal [-0x1b8, -0x1b0], ADAPTER::BINARIES.fetch(binaries.first).values_at('start_frame_offset', 'count_frame_offset')
  end

  def test_rebuild_lookup_preserves_raw_binary_binding_and_rejects_other_bytes
    Dir.mktmpdir('observer-identity-test-', '/tmp') do |directory|
      path = File.join(directory, 'fixture')
      bytes = 'x'.b * ADAPTER::NVCC_TEMPFILE_IDENTITIES.values.first.fetch('bytes')
      File.binwrite(path, bytes)
      candidate = binding(ADAPTER::CANONICAL_HELPER, Digest::SHA256.hexdigest(bytes)).merge('executable' => path)
      assert_nil ADAPTER.rebuilt_binary_spec(candidate)
      assert_raises(RuntimeError) { ADAPTER.rebuilt_binary_spec(candidate.merge('binary_sha256' => 'changed')) }
      assert_equal bytes, File.binread(path)
    end
  end

  def test_root_streams_are_pinned_to_individual_binaries_and_validation_shapes
    cases = {
      '5b471ff955d3c774a1adc312adad47f0b6aa68b7bad2b5208047920dd16f44ed' => %w[-v -r -n 513],
      'dc81d125d0757eb30e806f30a1fe2ea22e5ec67f93f1e4d270c2acfd111fc5ff' => %w[-v -r -x 65 -y 61 -z 67 -i 21],
      '3852a7656f9bebb362f08e15fa4beafd1548b0bf476756cac02a02883b4fda25' => %w[-v -r -n 33 -i 513],
      'a261b7a2ef267cd574a344ca666c78ed391103d852318a2105bd6b8cd628a074' => %w[-v -r -n 513],
      '8825960477b990be9216e39a7befb1daeb09f480d0dbd173ebeb4289f2320b2f' => %w[-v -r -n 513]
    }
    cases.each do |binary, args|
      spec = ADAPTER::BINARIES.fetch(binary)
      entry = ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), [], args: args).first
      assert_equal spec.merge('dtype' => 'f64le', 'width' => 8), entry
      assert_raises(RuntimeError) { ADAPTER.entries(binding('changed', binary), [], args: args) }
      assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, 'other'), [spec.fetch('location')], args: args) }
      assert_raises(RuntimeError) { ADAPTER.entries(binding(ADAPTER::CANONICAL_HELPER, binary), [], args: args[0...-1] + ['512']) }
    end
  end

  def test_corrected_ember_cholesky_has_a_separate_exact_output_boundary
    original = ADAPTER::BINARIES.fetch('a261b7a2ef267cd574a344ca666c78ed391103d852318a2105bd6b8cd628a074')
    corrected = ADAPTER::BINARIES.fetch('8825960477b990be9216e39a7befb1daeb09f480d0dbd173ebeb4289f2320b2f')
    assert_equal 'main+0x3331', corrected.fetch('location')
    refute_equal original.fetch('location'), corrected.fetch('location')
    assert_equal original.except('location'), corrected.except('location')
  end

  def test_second_nvcc_image_normalizes_only_its_reviewed_symbol_pid
    profile = ADAPTER::NVCC_TEMPFILE_IDENTITIES.fetch('dc81d125d0757eb30e806f30a1fe2ea22e5ec67f93f1e4d270c2acfd111fc5ff')
    bytes = 'x'.b * profile.fetch('bytes')
    offset = profile.fetch('filename_offset')
    filename = profile.fetch('prefix') + '000aa6da' + profile.fetch('suffix')
    bytes[offset, filename.bytesize] = filename
    original = bytes.dup
    digest = ADAPTER.normalized_nvcc_pid_digest(bytes, profile)
    bytes[offset + 7, 8] = 'ffffffff'
    assert_equal digest, ADAPTER.normalized_nvcc_pid_digest(bytes, profile)
    bytes[0] = 'y'
    refute_equal digest, ADAPTER.normalized_nvcc_pid_digest(bytes, profile)
    assert_nil ADAPTER.normalized_nvcc_pid_digest(original + 'x', profile)
    assert_nil ADAPTER.normalized_nvcc_pid_digest(original.sub('stencil3d', 'stencil2d'), profile)
  end
end
