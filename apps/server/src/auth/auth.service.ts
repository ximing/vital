import { createHash, randomBytes, randomUUID } from 'node:crypto';
import {
  DEFAULT_NOTIFICATION_PREFS,
  hhmmSchema,
  onboardingStateSchema,
  themePreferenceSchema,
  weekStartsOnSchema,
  type AuthMode,
  type AuthResponse,
  type ChangePasswordInput,
  type ExtensionAuthCodeResponse,
  type LoginInput,
  type NotificationPrefs,
  type OnboardingState,
  type RegisterInput,
  type UpdateMeInput,
  type UpdateOnboardingInput,
  type UserProfile,
} from '@vital/dto';
import { and, eq, isNull } from 'drizzle-orm';
import { config } from '../config.js';
import { getDb } from '../db/index.js';
import { isUniqueViolation } from '../db/pg.js';
import { extensionAuthCodes, lists, oidcIdentities, refreshTokens, users, type User } from '../db/schema.js';
import { AppError } from '../errors.js';
import { loadLlmPublic } from '../llm/settings.service.js';
import { inboxListValues } from '../lists/lists.service.js';
import { assertAvatarAttachment, resolveAccessUrl } from '../uploads/access-url.js';
import { logger } from '../utils/logger.js';
import { hashPassword, verifyPassword } from './password.js';
import { issueRefreshToken, revokeAllForUser, signAccessToken } from './token.service.js';

function onboardingOf(value: unknown): OnboardingState {
  const parsed = onboardingStateSchema.safeParse(value ?? {});
  return parsed.success ? parsed.data : {};
}

function themeOf(value: string): UserProfile['themePreference'] {
  const parsed = themePreferenceSchema.safeParse(value);
  return parsed.success ? parsed.data : 'system';
}

function weekStartsOnOf(value: number): UserProfile['weekStartsOn'] {
  const parsed = weekStartsOnSchema.safeParse(value);
  return parsed.success ? parsed.data : 1;
}

function hhmmOrNull(value: string | null): string | null {
  if (value === null) return null;
  const parsed = hhmmSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

function notificationsOf(user: User): NotificationPrefs {
  const allDay = hhmmSchema.safeParse(user.allDayNotifyTime);
  const briefTime = hhmmSchema.safeParse(user.morningBriefTime);
  return {
    taskRemind: user.notifyTaskRemind,
    taskDue: user.notifyTaskDue,
    agentInsights: user.notifyAgentInsights,
    dayRemind: user.notifyDayRemind,
    morningBrief: user.notifyMorningBrief,
    morningBriefTime: briefTime.success ? briefTime.data : DEFAULT_NOTIFICATION_PREFS.morningBriefTime,
    meetingPrep: user.notifyMeetingPrep,
    weeklyObserve: user.notifyWeeklyObserve,
    agentErrand: user.notifyAgentErrand,
    scheduleSuggest: user.scheduleSuggest,
    workHoursStart: hhmmSchema.safeParse(user.workHoursStart).success
      ? user.workHoursStart
      : DEFAULT_NOTIFICATION_PREFS.workHoursStart,
    workHoursEnd: hhmmSchema.safeParse(user.workHoursEnd).success
      ? user.workHoursEnd
      : DEFAULT_NOTIFICATION_PREFS.workHoursEnd,
    scheduleDayCapMinutes:
      user.scheduleDayCapMinutes >= 30 && user.scheduleDayCapMinutes <= 1440
        ? user.scheduleDayCapMinutes
        : DEFAULT_NOTIFICATION_PREFS.scheduleDayCapMinutes,
    quietHoursStart: hhmmOrNull(user.quietHoursStart),
    quietHoursEnd: hhmmOrNull(user.quietHoursEnd),
    allDayNotifyTime: allDay.success ? allDay.data : DEFAULT_NOTIFICATION_PREFS.allDayNotifyTime,
  };
}

async function avatarUrlOf(user: User): Promise<string | null> {
  if (user.avatarAttachmentId === null) return null;
  try {
    return await resolveAccessUrl(user.id, user.avatarAttachmentId, 21_600);
  } catch (err) {
    logger.warn('auth.avatar.unresolved', {
      userId: user.id,
      attachmentId: user.avatarAttachmentId,
      err: err instanceof Error ? err.message : String(err),
    });
    return null;
  }
}

export async function toProfile(user: User): Promise<UserProfile> {
  return {
    id: user.id,
    email: user.email,
    displayName: user.displayName,
    avatarAttachmentId: user.avatarAttachmentId,
    avatarUrl: await avatarUrlOf(user),
    timezone: user.timezone,
    locale: user.locale,
    themePreference: themeOf(user.themePreference),
    weekStartsOn: weekStartsOnOf(user.weekStartsOn),
    dailyModelCallLimit: user.dailyModelCallLimit,
    convertArchiveOnComplete: user.convertArchiveOnComplete,
    notifications: notificationsOf(user),
    onboarding: onboardingOf(user.onboarding),
    llm: await loadLlmPublic(user.id),
    createdAt: user.createdAt.toISOString(),
    updatedAt: user.updatedAt.toISOString(),
  };
}

function tokensFor(
  accessToken: string,
  refreshToken: string,
  mode: AuthMode,
): AuthResponse['tokens'] {
  if (mode === 'cookie') {
    return { accessToken, expiresIn: config.ACCESS_TOKEN_TTL_SECONDS };
  }
  return { accessToken, refreshToken, expiresIn: config.ACCESS_TOKEN_TTL_SECONDS };
}

export async function getUserEntity(userId: string): Promise<User> {
  const [user] = await getDb().select().from(users).where(eq(users.id, userId)).limit(1);
  if (!user) throw AppError.of(404, 'NOT_FOUND');
  return user;
}

export async function getAuthGate(
  userId: string,
): Promise<{ id: string; passwordChangedAt: Date | null }> {
  const [row] = await getDb()
    .select({ id: users.id, passwordChangedAt: users.passwordChangedAt })
    .from(users)
    .where(eq(users.id, userId))
    .limit(1);
  if (!row) throw AppError.of(404, 'NOT_FOUND');
  return row;
}

export async function getProfile(userId: string): Promise<UserProfile> {
  return await toProfile(await getUserEntity(userId));
}

export async function mobileAuthResponse(userId: string, deviceInfo?: string): Promise<AuthResponse> {
  const { response } = await buildAuthResponse(await getUserEntity(userId), 'bearer', deviceInfo);
  return response;
}

async function buildAuthResponse(
  user: User,
  mode: AuthMode,
  deviceInfo?: string,
): Promise<{ response: AuthResponse; refreshToken: string }> {
  const refreshToken = await issueRefreshToken(user.id, mode, deviceInfo);
  const accessToken = signAccessToken(user.id);
  return {
    response: { user: await toProfile(user), tokens: tokensFor(accessToken, refreshToken, mode) },
    refreshToken,
  };
}

export function localUserRow(input: {
  email: string;
  displayName: string;
  passwordHash: string | null;
  now?: Date;
}): User {
  const now = input.now ?? new Date();
  return {
    id: randomUUID(),
    email: input.email,
    passwordHash: input.passwordHash,
    displayName: input.displayName,
    avatarAttachmentId: null,
    timezone: 'Asia/Shanghai',
    locale: 'zh-CN',
    themePreference: 'system',
    weekStartsOn: 1,
    dailyModelCallLimit: config.AGENT_DAILY_MODEL_CALL_LIMIT,
    convertArchiveOnComplete: false,
    notifyTaskRemind: true,
    notifyTaskDue: true,
    notifyAgentInsights: true,
    notifyDayRemind: true,
    notifyMorningBrief: true,
    notifyMeetingPrep: true,
    notifyWeeklyObserve: true,
    notifyAgentErrand: true,
    scheduleSuggest: true,
    workHoursStart: '09:00',
    workHoursEnd: '18:00',
    scheduleDayCapMinutes: 540,
    quietHoursStart: null,
    quietHoursEnd: null,
    allDayNotifyTime: '09:00',
    morningBriefTime: '07:30',
    onboarding: {},
    passwordChangedAt: null,
    createdAt: now,
    updatedAt: now,
  };
}

export async function insertLocalAccount(user: User): Promise<void> {
  await getDb().transaction(async (tx) => {
    await tx.insert(users).values(user);
    await tx.insert(lists).values(inboxListValues(user.id, user.createdAt));
  });
}

/** Removes a user created in this request. No foreign keys, so children go in the same transaction. */
export async function deleteLocalAccount(userId: string): Promise<void> {
  await getDb().transaction(async (tx) => {
    await tx.delete(oidcIdentities).where(eq(oidcIdentities.userId, userId));
    await tx.delete(refreshTokens).where(eq(refreshTokens.userId, userId));
    await tx.delete(lists).where(eq(lists.userId, userId));
    await tx.delete(users).where(eq(users.id, userId));
  });
}

export async function registerUser(
  input: RegisterInput,
  mode: AuthMode,
  deviceInfo?: string,
): Promise<{ response: AuthResponse; refreshToken: string }> {
  const [existing] = await getDb()
    .select()
    .from(users)
    .where(eq(users.email, input.email))
    .limit(1);
  if (existing) throw AppError.of(409, 'EMAIL_ALREADY_REGISTERED');

  const passwordHash = await hashPassword(input.password);
  const { assertOidcEmailAvailable, provisionOidcRegistration } = await import('./oidc.service.js');
  await assertOidcEmailAvailable(input.email);

  const user = localUserRow({
    email: input.email,
    displayName: input.displayName,
    passwordHash,
  });
  let inserted = false;
  try {
    await insertLocalAccount(user);
    inserted = true;
    await provisionOidcRegistration(user, passwordHash);
  } catch (err) {
    if (inserted) {
      try {
        await deleteLocalAccount(user.id);
      } catch (cleanup) {
        logger.error('auth.register.rollback', cleanup instanceof Error ? cleanup.name : 'rollback');
      }
    }
    if (err instanceof AppError) throw err;
    if (isUniqueViolation(err)) throw AppError.of(409, 'EMAIL_ALREADY_REGISTERED');
    throw err;
  }
  return buildAuthResponse(user, mode, deviceInfo);
}

export async function loginUser(
  input: LoginInput,
  mode: AuthMode,
  deviceInfo?: string,
): Promise<{ response: AuthResponse; refreshToken: string }> {
  const [user] = await getDb().select().from(users).where(eq(users.email, input.email)).limit(1);
  if (
    !user ||
    user.passwordHash == null ||
    !(await verifyPassword(input.password, user.passwordHash))
  ) {
    logger.info('auth.login.fail', { email: input.email });
    throw AppError.of(401, 'INVALID_CREDENTIALS');
  }
  logger.info('auth.login.ok', { userId: user.id });
  return buildAuthResponse(user, mode, deviceInfo);
}

export async function changePassword(userId: string, input: ChangePasswordInput): Promise<void> {
  const user = await getUserEntity(userId);
  if (user.passwordHash == null) throw AppError.of(400, 'PASSWORD_NOT_SET');
  if (!(await verifyPassword(input.oldPassword, user.passwordHash))) {
    throw AppError.of(400, 'INVALID_OLD_PASSWORD');
  }
  const passwordHash = await hashPassword(input.newPassword);
  const changedAt = new Date();
  await getDb().transaction(async (tx) => {
    await tx
      .update(users)
      .set({
        passwordHash,
        passwordChangedAt: changedAt,
        updatedAt: changedAt,
      })
      .where(eq(users.id, user.id));
    await revokeAllForUser(userId, tx);
  });
}

export async function updateMe(userId: string, input: UpdateMeInput): Promise<UserProfile> {
  const patch: Partial<User> = { updatedAt: new Date() };
  if (input.displayName !== undefined) patch.displayName = input.displayName;
  if (input.avatarAttachmentId !== undefined) {
    if (input.avatarAttachmentId !== null) {
      await assertAvatarAttachment(userId, input.avatarAttachmentId);
    }
    patch.avatarAttachmentId = input.avatarAttachmentId;
  }
  if (input.timezone !== undefined) patch.timezone = input.timezone;
  if (input.locale !== undefined) patch.locale = input.locale;
  if (input.themePreference !== undefined) patch.themePreference = input.themePreference;
  if (input.weekStartsOn !== undefined) patch.weekStartsOn = input.weekStartsOn;
  if (input.dailyModelCallLimit !== undefined)
    patch.dailyModelCallLimit = input.dailyModelCallLimit;
  if (input.convertArchiveOnComplete !== undefined) {
    patch.convertArchiveOnComplete = input.convertArchiveOnComplete;
  }
  if (input.notifications !== undefined) {
    const current = await getUserEntity(userId);
    const nextStart =
      input.notifications.quietHoursStart !== undefined
        ? input.notifications.quietHoursStart
        : current.quietHoursStart;
    const nextEnd =
      input.notifications.quietHoursEnd !== undefined
        ? input.notifications.quietHoursEnd
        : current.quietHoursEnd;
    if ((nextStart === null) !== (nextEnd === null)) {
      throw AppError.of(400, 'VALIDATION_ERROR');
    }
    if (input.notifications.taskRemind !== undefined) {
      patch.notifyTaskRemind = input.notifications.taskRemind;
    }
    if (input.notifications.taskDue !== undefined) {
      patch.notifyTaskDue = input.notifications.taskDue;
    }
    if (input.notifications.agentInsights !== undefined)
      patch.notifyAgentInsights = input.notifications.agentInsights;
    if (input.notifications.dayRemind !== undefined)
      patch.notifyDayRemind = input.notifications.dayRemind;
    if (input.notifications.morningBrief !== undefined)
      patch.notifyMorningBrief = input.notifications.morningBrief;
    if (input.notifications.meetingPrep !== undefined)
      patch.notifyMeetingPrep = input.notifications.meetingPrep;
    if (input.notifications.weeklyObserve !== undefined)
      patch.notifyWeeklyObserve = input.notifications.weeklyObserve;
    if (input.notifications.agentErrand !== undefined)
      patch.notifyAgentErrand = input.notifications.agentErrand;
    if (input.notifications.scheduleSuggest !== undefined)
      patch.scheduleSuggest = input.notifications.scheduleSuggest;
    if (input.notifications.workHoursStart !== undefined || input.notifications.workHoursEnd !== undefined) {
      const start = input.notifications.workHoursStart ?? current.workHoursStart;
      const end = input.notifications.workHoursEnd ?? current.workHoursEnd;
      if (end <= start) throw AppError.of(400, 'VALIDATION_ERROR');
      if (input.notifications.workHoursStart !== undefined) patch.workHoursStart = input.notifications.workHoursStart;
      if (input.notifications.workHoursEnd !== undefined) patch.workHoursEnd = input.notifications.workHoursEnd;
    }
    if (input.notifications.scheduleDayCapMinutes !== undefined)
      patch.scheduleDayCapMinutes = input.notifications.scheduleDayCapMinutes;
    if (input.notifications.morningBriefTime !== undefined)
      patch.morningBriefTime = input.notifications.morningBriefTime;
    if (input.notifications.quietHoursStart !== undefined) patch.quietHoursStart = nextStart;
    if (input.notifications.quietHoursEnd !== undefined) patch.quietHoursEnd = nextEnd;
    if (input.notifications.allDayNotifyTime !== undefined) {
      patch.allDayNotifyTime = input.notifications.allDayNotifyTime;
    }
  }
  await getDb().update(users).set(patch).where(eq(users.id, userId));
  return getProfile(userId);
}

const EXTENSION_CODE_TTL_SECONDS = 120;

function sha256(input: string): string {
  return createHash('sha256').update(input).digest('hex');
}

export async function createExtensionAuthCode(userId: string): Promise<ExtensionAuthCodeResponse> {
  await getUserEntity(userId);
  const code = randomBytes(32).toString('base64url');
  const now = new Date();
  await getDb()
    .insert(extensionAuthCodes)
    .values({
      id: randomUUID(),
      userId,
      codeHash: sha256(code),
      expiresAt: new Date(now.getTime() + EXTENSION_CODE_TTL_SECONDS * 1000),
      usedAt: null,
      createdAt: now,
    });
  return { code, expiresIn: EXTENSION_CODE_TTL_SECONDS };
}

export async function exchangeExtensionAuthCode(
  code: string,
  deviceInfo?: string,
): Promise<{ response: AuthResponse; refreshToken: string }> {
  const hash = sha256(code);
  const now = new Date();
  const claimed = await getDb().transaction(async (tx) => {
    const [row] = await tx
      .select()
      .from(extensionAuthCodes)
      .where(eq(extensionAuthCodes.codeHash, hash))
      .limit(1);
    if (!row || row.usedAt !== null || row.expiresAt.getTime() <= now.getTime()) {
      throw AppError.of(400, 'AUTH_CODE_INVALID');
    }
    const updated = await tx
      .update(extensionAuthCodes)
      .set({ usedAt: now })
      .where(and(eq(extensionAuthCodes.id, row.id), isNull(extensionAuthCodes.usedAt)))
      .returning({ userId: extensionAuthCodes.userId });
    const claimedRow = updated[0];
    if (!claimedRow) throw AppError.of(400, 'AUTH_CODE_INVALID');
    return claimedRow;
  });
  const user = await getUserEntity(claimed.userId);
  return buildAuthResponse(user, 'bearer', deviceInfo ?? 'chrome-extension');
}

export async function updateOnboarding(
  userId: string,
  input: UpdateOnboardingInput,
): Promise<UserProfile> {
  const user = await getUserEntity(userId);
  const next: OnboardingState = { ...onboardingOf(user.onboarding), ...input };
  await getDb()
    .update(users)
    .set({ onboarding: next, updatedAt: new Date() })
    .where(eq(users.id, userId));
  return getProfile(userId);
}
