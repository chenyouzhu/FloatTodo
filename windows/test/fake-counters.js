'use strict';
// 测试用的假 PowerShell 小助手：像 Windows 上读性能计数那样，每 0.3 秒回一轮固定的数。
//   node fake-counters.js            只有 GPU
//   node fake-counters.js programs   连各程序一起

const programs = process.argv[2] === 'programs';
const luid = 'luid_0x00000000_0x0000D1E3_phys_0';
function round() {
  const lines = [
    `g\tpid_100_${luid}_eng_0_engtype_3D\t30`,
    `g\tpid_200_${luid}_eng_0_engtype_3D\t12.5`,
    `g\tpid_200_${luid}_eng_3_engtype_VideoDecode\t40`,
    `g\tpid_300_luid_0x00000000_0x0000AAAA_phys_0_eng_0_engtype_3D\t5`,
    `m\t${luid}\t1073741824\t0`,
    'm\tluid_0x00000000_0x0000AAAA_phys_0\t0\t268435456',
  ];
  if (programs) {
    lines.push('@programs',
      'p\t100\tchrome\t150\t500000000\t1000\t0',
      'p\t101\tchrome#1\t50\t300000000\t0\t2000',
      'p\t200\tvlc\t20\t100000000\t5000000\t0',
      'p\t0\t_Total\t800\t0\t0\t0',
      'p\t坏\t行');
  }
  lines.push('@end');
  process.stdout.write(lines.join('\r\n') + '\r\n');
}
setInterval(round, 300);
round();
