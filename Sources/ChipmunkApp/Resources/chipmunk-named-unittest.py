"""Fixed exact-file unittest harness for Chipmunk's isolated Python worker.

No model-provided command or shell parsing. Selection is one direct method of
one direct top-level class in the exact reviewed file. Untrusted Python can
still be deceptive, so the result is an observed runner result, not attestation.
"""
import ast
import hashlib
import importlib.util
import inspect
import json
import pathlib
import sys
import traceback
import unittest


def main():
    if len(sys.argv) != 7:
        return 2
    root, relative, suite_name, method_name, request_id, expected_digest = sys.argv[1:]
    root = pathlib.Path(root).resolve(strict=True)
    path = (root / relative).resolve(strict=True)
    if not path.is_relative_to(root):
        print("Reviewed test is outside isolated fixture.")
        return 2
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != expected_digest:
        print("Reviewed test bytes changed before loading.")
        return 2
    tree = ast.parse(data.decode("utf-8-sig"), filename=str(path))
    classes = [node for node in tree.body if isinstance(node, ast.ClassDef) and node.name == suite_name]
    if len(classes) != 1:
        print("Expected exactly one direct reviewed test class.")
        return 2
    methods = [node for node in classes[0].body
               if isinstance(node, ast.FunctionDef) and node.name == method_name]
    if len(methods) != 1:
        print("Expected exactly one direct synchronous reviewed test method.")
        return 2
    sys.path.insert(0, str(root))
    if path.parent != root:
        sys.path.insert(0, str(path.parent))
    module_name = "_chipmunk_exact_reviewed_test"
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        print("The exact reviewed test file could not be loaded.")
        return 2
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    cls = vars(module).get(suite_name)
    if not isinstance(cls, type) or not issubclass(cls, unittest.TestCase) or cls.__module__ != module_name:
        print("Reviewed class was not defined as a unittest.TestCase in this file.")
        return 2
    method = vars(cls).get(method_name)
    if not inspect.isfunction(method) or inspect.iscoroutinefunction(method) or method.__module__ != module_name:
        print("Reviewed method was not a direct test function in this file.")
        return 2
    if pathlib.Path(inspect.getsourcefile(method) or "").resolve() != path:
        print("Reviewed method source identity did not match.")
        return 2
    run = unittest.TextTestRunner(stream=sys.stderr, verbosity=2).run(unittest.TestSuite([cls(method_name)]))
    receipt = dict(id=request_id, path=relative, suite=suite_name, method=method_name,
                   sourceDigest=expected_digest, testsRun=run.testsRun, failures=len(run.failures),
                   errors=len(run.errors), skipped=len(run.skipped), expectedFailures=len(run.expectedFailures),
                   unexpectedSuccesses=len(run.unexpectedSuccesses))
    print("CHIPMUNK_NAMED_UNITTEST_RECEIPT:" + json.dumps(receipt, separators=(",", ":"), ensure_ascii=True), flush=True)
    if run.testsRun != 1 or run.skipped or run.expectedFailures or run.unexpectedSuccesses:
        return 3
    return 0 if run.wasSuccessful() else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception:
        traceback.print_exc()
        raise SystemExit(2)
