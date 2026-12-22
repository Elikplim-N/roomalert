import crypto from 'node:crypto';
import jwt from 'jsonwebtoken';
import type { Request, Response, NextFunction } from 'express';

export type UserRole = 'superadmin' | 'company_admin' | 'viewer';

export interface AuthPayload {
  userId: number;
  companyId: number;
  email: string;
  name: string;
  role: UserRole;
}

export interface AuthedRequest extends Request {
  user?: AuthPayload;
}

const DEFAULT_DEV_SECRET = 'roomalert-dev-secret-change-in-production';
let ephemeralSecret: string | null = null;

/**
 * JWT signing secret. In production a missing/default JWT_SECRET would let
 * anyone forge tokens with the public dev secret, so we fall back to a random
 * per-process secret instead (sessions reset on restart) and warn loudly.
 * render.yaml generates JWT_SECRET automatically.
 */
export function getJwtSecret(): string {
  const configured = process.env.JWT_SECRET?.trim();
  if (configured && configured !== DEFAULT_DEV_SECRET) return configured;
  if (process.env.NODE_ENV === 'production') {
    if (!ephemeralSecret) {
      ephemeralSecret = crypto.randomBytes(48).toString('hex');
      console.warn('[auth] JWT_SECRET is not set - using a random per-process secret. Set JWT_SECRET so sessions survive restarts.');
    }
    return ephemeralSecret;
  }
  return DEFAULT_DEV_SECRET;
}

export function hashPassword(password: string): string {
  const salt = crypto.randomBytes(16).toString('hex');
  const derived = crypto.scryptSync(password, salt, 64).toString('hex');
  return `${salt}:${derived}`;
}

export function verifyPassword(password: string, stored: string): boolean {
  const parts = stored.split(':');
  if (parts.length !== 2) return false;
  const [salt, keyHex] = parts;
  const derived = crypto.scryptSync(password, salt, 64);
  const storedBuf = Buffer.from(keyHex, 'hex');
  if (derived.length !== storedBuf.length) return false;
  return crypto.timingSafeEqual(derived, storedBuf);
}

export function generateDeviceKey(): { raw: string; hash: string; prefix: string } {
  const raw = `ra_live_${crypto.randomBytes(20).toString('hex')}`;
  const hash = hashDeviceKey(raw);
  const prefix = raw.slice(0, 14);
  return { raw, hash, prefix };
}

export function hashDeviceKey(raw: string): string {
  return crypto.createHash('sha256').update(raw.trim()).digest('hex');
}

/** Constant-time comparison of a presented device key against its stored hash. */
export function deviceKeyMatches(raw: string, storedHash: string): boolean {
  if (!raw || !storedHash) return false;
  const a = Buffer.from(hashDeviceKey(raw), 'hex');
  const b = Buffer.from(storedHash, 'hex');
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

/**
 * Minimal in-memory fixed-window rate limiter (per key), used for login and
 * first-run setup to slow down password guessing. Single-instance only, which
 * matches the Render free/starter plan deployment.
 */
export function createRateLimiter(maxAttempts: number, windowMs: number) {
  const hits = new Map<string, { count: number; resetAt: number }>();
  return {
    /** Returns seconds to wait if the key is blocked, otherwise 0 (and counts the hit). */
    hit(key: string, now = Date.now()): number {
      const entry = hits.get(key);
      if (!entry || entry.resetAt <= now) {
        hits.set(key, { count: 1, resetAt: now + windowMs });
        if (hits.size > 10_000) {
          for (const [k, v] of hits) if (v.resetAt <= now) hits.delete(k);
        }
        return 0;
      }
      entry.count += 1;
      return entry.count > maxAttempts ? Math.ceil((entry.resetAt - now) / 1000) : 0;
    },
    reset(key: string): void {
      hits.delete(key);
    },
  };
}

export function signToken(payload: AuthPayload): string {
  return jwt.sign(payload, getJwtSecret(), { expiresIn: '7d' });
}

export function verifyToken(token: string): AuthPayload | null {
  try {
    return jwt.verify(token, getJwtSecret()) as AuthPayload;
  } catch {
    return null;
  }
}

export function requireAuth(req: AuthedRequest, res: Response, next: NextFunction): void {
  const header = req.headers.authorization || '';
  const token = header.startsWith('Bearer ') ? header.slice(7).trim() : '';
  if (!token) {
    res.status(401).json({ error: 'Authentication required' });
    return;
  }
  const payload = verifyToken(token);
  if (!payload) {
    res.status(401).json({ error: 'Invalid or expired token' });
    return;
  }
  req.user = payload;
  next();
}

export function requireRole(...roles: UserRole[]) {
  return (req: AuthedRequest, res: Response, next: NextFunction): void => {
    if (!req.user) {
      res.status(401).json({ error: 'Authentication required' });
      return;
    }
    if (!roles.includes(req.user.role)) {
      res.status(403).json({ error: 'Insufficient permissions' });
      return;
    }
    next();
  };
}
