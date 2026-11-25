# frozen_string_literal: true
require 'minitest/autorun'
require 'open3'
require 'json'

class FullArrayObserverRegistersTest < Minitest::Test
  def test_read_only_register_count_and_bounds_with_fail_closed_guards
    # Extract only the breakpoint class, not the GDB program-launching top level.
    # The fake inferior intentionally exposes no memory/register writing methods.
    script = <<~'PYTHON'
      import ast, hashlib, json, os, re, struct, sys, tempfile, types
      with open(sys.argv[1], encoding="utf-8") as stream:
          tree = ast.parse(stream.read())
      definition = next(node for node in tree.body if isinstance(node, ast.ClassDef) and node.name == "ArrayBoundary")
      payload = struct.pack("<ddd", 1.25, 2.5, -3.0)
      code_bytes = bytes.fromhex("f30f1efa")
      class Inferior:
          def architecture(self):
              return types.SimpleNamespace(name=lambda: "i386:x86-64")
          def read_memory(self, address, count):
              if address == 0x4000:
                  return code_bytes[:count]
              if 0x1000 <= address <= 0x1000 + len(payload):
                  return payload[address - 0x1000:address - 0x1000 + count]
              raise RuntimeError("Unexpected memory read")
      registers = {"rip": 0x4000, "r8": 0x1000, "rdx": 3, "rax": 0x1018}
      gdb = types.SimpleNamespace(Breakpoint=object, selected_inferior=lambda: Inferior(),
                                  newest_frame=lambda: types.SimpleNamespace(read_register=lambda name: registers[name]))
      scope = dict(gdb=gdb, hashlib=hashlib, os=os, struct=struct, re=re,
                   max_bytes=64 * 1024 * 1024, captures=[], errors=[])
      exec(compile(ast.Module(body=[definition], type_ignores=[]), sys.argv[1], "exec"), scope)
      base = {"abi": "register_count", "start_register": "r8", "count_register": "rdx",
              "name": "OptionPricesBlock", "instruction_hex": "f30f1efa"}
      def capture(entry, updates=None):
          saved = registers.copy()
          registers.update(updates or {})
          with tempfile.TemporaryDirectory(prefix="observer-register-test-", dir="/tmp") as directory:
              scope.update(output_dir=directory, captures=[], errors=[])
              point = object.__new__(scope["ArrayBoundary"])
              point.entry, point.width, point.dtype, point.symbol = entry, 8, "f64le", "reviewed_symbol"
              stopped = point.stop()
              rows, errors = scope["captures"], scope["errors"]
              data = None
              if rows:
                  with open(os.path.join(directory, rows[0]["file"]), "rb") as stream:
                      data = stream.read()
          registers.clear()
          registers.update(saved)
          return stopped, rows, errors, data
      stopped, rows, errors, data = capture(base)
      assert not stopped and not errors and data == payload and rows[0]["elements"] == 3
      assert rows[0]["sha256"] == hashlib.sha256(payload).hexdigest()
      stopped, rows, errors, data = capture(dict(base, abi="register_bounds", end_register="rax"))
      assert not stopped and not errors and data == payload
      stopped, rows, errors, data = capture(base, {"rdx": 0})
      assert not stopped and not errors and data == b"" and rows[0]["elements"] == 0
      invalid = [
          (dict(base, start_register="rsp"), {}),
          (dict(base, count_register="rip"), {}),
          (dict(base, instruction_hex="00"), {}),
          (base, {"rdx": -1}),
          (base, {"rdx": 2**63}),
          (dict(base, abi="register_bounds", end_register="rax"), {"rax": 0x0fff}),
      ]
      for entry, updates in invalid:
          stopped, rows, errors, data = capture(entry, updates)
          assert stopped and errors and not rows and data is None
      assert payload == struct.pack("<ddd", 1.25, 2.5, -3.0) and code_bytes == bytes.fromhex("f30f1efa")
      print(json.dumps({"positive_cases": 3, "rejected_cases": len(invalid), "memory_writes": 0}))
    PYTHON
    path = File.expand_path('../tools/validation_audit/full_array_observer.py', __dir__)
    out, err, status = Open3.capture3('python3', '-c', script, path)
    assert status.success?, "#{out}\n#{err}"
    assert_equal({ 'positive_cases' => 3, 'rejected_cases' => 6, 'memory_writes' => 0 }, JSON.parse(out))
  end
end
