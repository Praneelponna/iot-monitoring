import type { FastifyError, FastifyReply, FastifyRequest } from 'fastify';
import { ZodError, type ZodType } from 'zod';

export class AppError extends Error {
  constructor(
    readonly statusCode: number,
    readonly code: string,
    message: string,
    readonly details?: unknown,
  ) {
    super(message);
  }
}

export const badRequest = (message: string, details?: unknown) => new AppError(400, 'bad_request', message, details);
export const unauthorized = (message = 'Authentication required') => new AppError(401, 'unauthorized', message);
export const forbidden = (message = 'You do not have permission to do this') => new AppError(403, 'forbidden', message);
export const notFound = (what = 'Resource') => new AppError(404, 'not_found', `${what} not found`);
export const conflict = (message: string) => new AppError(409, 'conflict', message);

/** Parses input with a zod schema, converting failures to a 400 with field details. */
export function parse<T>(schema: ZodType<T>, input: unknown): T {
  const r = schema.safeParse(input);
  if (!r.success) throw validationError(r.error);
  return r.data;
}

export function validationError(err: ZodError): AppError {
  return new AppError(
    400,
    'validation_failed',
    'Request validation failed',
    err.issues.map((i) => ({ path: i.path.join('.'), message: i.message })),
  );
}

export function errorHandler(err: FastifyError | AppError | Error, req: FastifyRequest, reply: FastifyReply) {
  if (err instanceof AppError) {
    return reply.status(err.statusCode).send({ error: { code: err.code, message: err.message, details: err.details } });
  }
  if (err instanceof ZodError) {
    const e = validationError(err);
    return reply.status(400).send({ error: { code: e.code, message: e.message, details: e.details } });
  }
  const fe = err as FastifyError;
  if (fe.statusCode && fe.statusCode < 500) {
    const code = fe.statusCode === 429 ? 'rate_limited' : fe.statusCode === 413 ? 'payload_too_large' : 'bad_request';
    return reply.status(fe.statusCode).send({ error: { code, message: fe.message } });
  }
  // Postgres constraint violations that slipped past validation
  const pgCode = (err as { code?: string }).code;
  if (pgCode === '23505') return reply.status(409).send({ error: { code: 'conflict', message: 'A record with these values already exists' } });
  if (pgCode === '23514' || pgCode === '22P02') return reply.status(400).send({ error: { code: 'bad_request', message: 'Invalid value' } });
  req.log.error({ err }, 'unhandled error');
  return reply.status(500).send({ error: { code: 'internal_error', message: 'Internal server error' } });
}
