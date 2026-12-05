'use strict';
// 测试用的假 ssh：不连任何地方，读掉标准输入里的脚本，然后像服务器那样回一些固定的数。
//   node fake-ssh.js ok       每秒回一轮，一直到被关掉
//   node fake-ssh.js once     回一轮就正常退出（像服务器上的脚本跑满一小时）
//   node fake-ssh.js denied   像登录被拒绝那样报错退出

const mode = process.argv[2] || 'ok';
process.stdin.on('data', () => {});
process.stdin.on('error', () => {});

if (mode === 'denied') {
  process.stderr.write('user@fake-host: Permission denied (publickey).\r\n');
  process.exit(255);
}

let i = 0;
let busy = 1000;
let idle = 7800;
process.stdout.write('cpu  1000 0 500 8000 500 0 0 0 0 0\n');
function round() {
  busy += 300;
  idle += 700;
  const lines = [
    `@tick ${i}`,
    `cpu  ${busy} 0 600 ${idle} 600 0 0 0 0 0`,
    'ncpu 64',
    'load 3.20 2.90 2.50 2/1000 12345',
    'MemTotal:       100000000 kB',
    'MemAvailable:   40000000 kB',
  ];
  if (i % 2 === 0) lines.push('uu alice 12.50 40000000 8', 'uu bob 0.20 1000000 2', 'uu root 0.00 300000 120', '@users');
  if (i % 6 === 0) {
    lines.push('home /home', 'disk 1000000000 920000000 80000000 /home', 'disk 500000000 100000000 400000000 /', 'gpu 35, 976, 12288',
      'gu alice 900 35 0', '@slow');
  }
  lines.push('@end');
  process.stdout.write(lines.join('\r\n') + '\r\n');
  i += 1;
  if (mode === 'once') process.exit(0);
}
setTimeout(() => { round(); if (mode !== 'once') setInterval(round, 1000); }, 300);
