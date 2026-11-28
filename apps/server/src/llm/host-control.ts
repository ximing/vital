import { HostControlError, type ErrorRecord } from '@soiljs/agent';
import { DeferredAgentJobError, LostAgentJobLeaseError } from '../agent/job-runtime.js';
import { AppError } from '../errors.js';
const admissionErrors = new WeakSet<Error>();
export function isHostControl(error: unknown): boolean {
  return isJobControl(error) || (error instanceof Error && admissionErrors.has(error));
}
export function isJobControl(error: unknown): boolean {
  return error instanceof DeferredAgentJobError || error instanceof LostAgentJobLeaseError;
}
export function hostControl(
  error: unknown,
  requestStage: 'admission_rejected' | 'dispatched' = 'admission_rejected',
): unknown {
  if (error instanceof DeferredAgentJobError)
    return new HostControlError({
      code: 'VITAL_DEFERRED',
      message: 'Model admission deferred',
      requestStage,
      details: { reason: error.reason, nextAttemptAt: error.nextAttemptAt.toISOString() },
    });
  if (error instanceof LostAgentJobLeaseError)
    return new HostControlError({
      code: 'VITAL_LEASE_LOST',
      message: 'Agent job lease lost',
      requestStage,
    });
  if (error instanceof AppError)
    return new HostControlError({
      code: error.code,
      message: 'Model admission rejected',
      requestStage,
      details: { httpStatus: error.status },
    });
  return error;
}
export function restoreControl(record?: ErrorRecord): Error | undefined {
  if (!record) return undefined;
  if (
    record.code === 'VITAL_DEFERRED' &&
    typeof record.details?.reason === 'string' &&
    typeof record.details.nextAttemptAt === 'string'
  )
    return new DeferredAgentJobError(record.details.reason, new Date(record.details.nextAttemptAt));
  if (record.code === 'VITAL_LEASE_LOST') return new LostAgentJobLeaseError();
  if (typeof record.details?.httpStatus === 'number') {
    const error = new AppError(record.details.httpStatus, record.code, record.message);
    if (record.requestStage === 'admission_rejected') admissionErrors.add(error);
    return error;
  }
  return undefined;
}
