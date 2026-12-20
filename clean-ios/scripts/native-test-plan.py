"""Compare xcresult test cases against every registered native XCTest on this exact source tree."""
from collections import Counter
import json
from pathlib import Path
import re
import sys

def verify(result, root):
    expected = Counter()
    for folder in ['NativeUITests', 'NativeChatTests']:
        for swift in (root / folder).glob('*.swift'):
            text = swift.read_text()
            names = re.findall(r'^\s*func (test\w+)\s*\(', text, re.M)
            if not names:
                continue
            classes = re.findall(r'\bclass (\w+)\s*:\s*XCTestCase\b', text)
            if len(classes) != 1:
                raise ValueError(f'Expected one XCTestCase in {swift.name}')
            expected.update((classes[0], name) for name in names)
    if len(expected) < 8 or any(n != 1 for n in expected.values()):
        raise ValueError('Native gate missing expected protocol, native card, or app tests')
    actual = Counter()
    todo = list(result['testNodes'])
    while todo:
        node = todo.pop()
        if node.get('nodeType') != 'Test Case':
            todo.extend(node.get('children', []))
            continue
        identifier = node['nodeIdentifier']
        match = re.search(r'(\w+)/(test\w+)(?:\(\))?$', identifier)
        if not match or node.get('result') != 'Passed':
            raise ValueError(f'Not passed: {identifier}: {node.get("result")}')
        actual.update([match.groups()])
    if actual != expected:
        raise ValueError(f'Exact native coverage failed: missing={expected-actual}, unexpected={actual-expected}')
    print(f'All {sum(actual.values())} registered native tests passed exactly once, including UI acceptance.')

if __name__ == '__main__':
    verify(json.loads(Path(sys.argv[1]).read_text()), Path(__file__).resolve().parents[1])
