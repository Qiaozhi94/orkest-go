#!/usr/bin/env python3
"""重跑之后仍失败的测试，必须全部在 known-env-failures.txt 里（ATELIER，非上游文件）。

  python3 atelier/ci/check_failures.py <flutter test 的 JSON 报告>

报告不完整（运行中途被杀、没有 done 事件）即失败；出现清单之外的失败即失败并列出；
清单里的用例这次通过了，只提示（说明可以从清单删掉了）。
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def known():
    with open(os.path.join(HERE, 'known-env-failures.txt'), encoding='utf-8') as fh:
        return {line.strip() for line in fh if line.strip() and not line.startswith('#')}


def failures(report):
    suites, names, failed, passed, finished = {}, {}, set(), set(), False
    with open(report, encoding='utf-8') as fh:
        for line in fh:
            try:
                event = json.loads(line)
            except ValueError:
                continue
            kind = event.get('type')
            if kind == 'suite':
                suites[event['suite']['id']] = os.path.relpath(event['suite']['path'])
            elif kind == 'testStart':
                test = event['test']
                name = test['name']
                suite = suites.get(test['suiteID'], '')
                # 打包运行时名字已带「test/<文件> 」前缀；单文件运行时补上文件路径。
                if not name.startswith('test/') and suite.startswith('test/'):
                    name = f'{suite} {name}'
                names[test['id']] = name
            elif kind == 'testDone' and not event.get('hidden'):
                name = names.get(event['testID'], '?')
                (passed if event['result'] == 'success' else failed).add(name)
            elif kind == 'error':
                failed.add(names.get(event['testID'], '?'))
            elif kind == 'done':
                finished = True
    return finished, failed, passed


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    finished, failed, passed = failures(sys.argv[1])
    if not finished:
        sys.exit(f'{sys.argv[1]}：报告不完整（运行中途停止）')
    allowed = known()
    unexpected = sorted(failed - allowed)
    for name in sorted(failed & allowed):
        print(f'已知环境性失败（known-env-failures.txt）：{name}')
    for name in sorted(allowed & passed):
        print(f'::notice::清单里的用例这次通过了，可以从 known-env-failures.txt 删掉：{name}')
    if unexpected:
        print('清单之外的失败：')
        for name in unexpected:
            print(f'  {name}')
        sys.exit(1)
    print(f'通过：失败 {len(failed)} 条，全部在已知环境性失败清单里')


if __name__ == '__main__':
    main()
