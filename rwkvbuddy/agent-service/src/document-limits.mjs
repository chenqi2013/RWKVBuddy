// Extraction/cache limits are independent of the bounded excerpts sent to a model.
export const MAX_SNAPSHOT_TEXT_BYTES = 16 * 1024 * 1024;
export function documentTextLimit(extension) {
  return (extension === '.xlsx' ? 8 : 1) * 1024 * 1024;
}
