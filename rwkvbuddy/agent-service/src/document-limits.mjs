// Extraction/cache limits are independent of the bounded excerpts sent to a model.
export const MAX_SNAPSHOT_TEXT_BYTES = 16 * 1024 * 1024;
export const DOCUMENT_READER_REVISION = 'documents-8mb-20261210';
export const MAX_DOCUMENT_TEXT_BYTES = 8 * 1024 * 1024;
export function documentTextLimit() { return MAX_DOCUMENT_TEXT_BYTES; }
export function documentReaderInfo(serviceDirectory) {
  return { revision: DOCUMENT_READER_REVISION, serviceDirectory,
    maxExtractedTextBytes: MAX_DOCUMENT_TEXT_BYTES, maxCachedTextBytes: MAX_SNAPSHOT_TEXT_BYTES };
}
