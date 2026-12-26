import { writeFileSync } from 'node:fs';

// Loaded in the CLI process. The driver generates input and checks the CSV separately.
process.once('exit', () => {
  writeFileSync(process.env.MOONFLAT_BENCH_RSS, JSON.stringify({
    peakRssKiB: process.resourceUsage().maxRSS,
    firstRowMs: performance.getEntriesByName('moonflat:first-row')[0]?.startTime,
  }));
});
