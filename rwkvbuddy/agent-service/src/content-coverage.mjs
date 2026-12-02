// Byte-identical files share their supplied text. An OCR/extraction result is
// not itself evidence of delivery to a model: at least one copy must be cited.
export function contentCoverage(coverage) {
  if (!coverage || Array.isArray(coverage.reused)) return coverage;
  const unread = new Set(coverage.unread || []);
  const incomplete = new Set(coverage.incomplete || []);
  const excluded = new Set((coverage.excluded || []).map(item => item.path));
  const reused = [];
  for (const group of coverage.duplicates || []) {
    const supplied = group.filter(path => !unread.has(path) && !excluded.has(path));
    const sourcePath = supplied.find(path => !incomplete.has(path)) || supplied[0];
    if (!sourcePath) continue;
    const partial = incomplete.has(sourcePath);
    for (const path of group) {
      if (excluded.has(path)) continue;
      if (unread.delete(path)) {
        reused.push({ path, sourcePath, partial });
        if (partial) incomplete.add(path);
      }
      if (!partial) incomplete.delete(path);
    }
  }
  return { ...coverage, covered: (coverage.provided || 0) + reused.length, reused,
    unread: [...unread], incomplete: [...incomplete],
    partial: Boolean(excluded.size || unread.size || incomplete.size) };
}
