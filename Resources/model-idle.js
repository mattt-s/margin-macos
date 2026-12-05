export const MODEL_IDLE_DEFAULT_MINUTES = 5;

export function validateModelIdleMinutes(value) {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0.5 || value > 1440 || Math.abs(value * 10 - Math.round(value * 10)) > 1e-8) throw new Error('Enter 0.5–1440.0 minutes, with at most one decimal place.');
  return Math.round(value * 10) / 10;
}

export function ollamaKeepAlive(minutes = MODEL_IDLE_DEFAULT_MINUTES) {
  return `${Math.round(validateModelIdleMinutes(minutes) * 60)}s`;
}
