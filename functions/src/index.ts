import {onCall, HttpsError} from "firebase-functions/v2/https";
import {onSchedule} from "firebase-functions/v2/scheduler";
import {initializeApp} from "firebase-admin/app";
import {getAuth} from "firebase-admin/auth";
import {getFirestore, FieldValue, Timestamp} from "firebase-admin/firestore";
import {defineSecret} from "firebase-functions/params";

// 🔒 セキュリティモジュールのインポート
import {InputValidator} from "./validators";
import {AnomalyDetector} from "./anomalyDetection";
import {IPRateLimiter} from "./ipRateLimit";
import {SecurityAuditor} from "./advancedAudit";

initializeApp();
const db = getFirestore();

// =====================================================
// シークレットの定義
// =====================================================
const maxFriendRequestsPerMinute = defineSecret("MAX_FRIEND_REQUESTS_PER_MINUTE");
const maxFriendRemovalsPerMinute = defineSecret("MAX_FRIEND_REMOVALS_PER_MINUTE");
const maxGeneralOpsPerMinute = defineSecret("MAX_GENERAL_OPERATIONS_PER_MINUTE");

// =====================================================
// 動的レート制限取得
// =====================================================
function getRateLimit(action: string): number {
  try {
    switch (action) {
    case "sendFriendRequest":
    case "acceptFriendRequest":
      return parseInt(maxFriendRequestsPerMinute.value() || "10", 10);
    case "removeFriend":
      return parseInt(maxFriendRemovalsPerMinute.value() || "20", 10);
    default:
      return parseInt(maxGeneralOpsPerMinute.value() || "30", 10);
    }
  } catch (e) {
    console.warn("Secret not configured, using default rate limits");
    return 10;
  }
}
// =====================================================
// レート制限チェック（動的版）
// =====================================================
async function checkRateLimit(
  uid: string,
  action: string,
  windowMs: number = 60 * 1000
): Promise<void> {
  const maxAttempts = getRateLimit(action);
  const now = Date.now();
  const rateLimitRef = db.collection("rateLimits").doc(`${uid}_${action}`);

  await db.runTransaction(async (tx) => {
    const doc = await tx.get(rateLimitRef);

    if (doc.exists) {
      const data = doc.data();
      const attempts = data?.attempts || 0;
      const resetTime = data?.resetTime?.toMillis() || 0;

      if (now < resetTime) {
        if (attempts >= maxAttempts) {
          const waitSeconds = Math.ceil((resetTime - now) / 1000);
          throw new HttpsError(
            "resource-exhausted",
            `試行回数が上限に達しました。${waitSeconds}秒後に再試行してください。`
          );
        }
        tx.update(rateLimitRef, {
          attempts: attempts + 1,
          lastAttempt: Timestamp.now(),
        });
      } else {
        tx.set(rateLimitRef, {
          attempts: 1,
          resetTime: Timestamp.fromMillis(now + windowMs),
          lastAttempt: Timestamp.now(),
        });
      }
    } else {
      tx.set(rateLimitRef, {
        attempts: 1,
        resetTime: Timestamp.fromMillis(now + windowMs),
        lastAttempt: Timestamp.now(),
      });
    }
  });
}

// =====================================================
// セキュリティログ記録
// =====================================================
async function logSecurityEvent(
  eventType: string,
  uid: string,
  details: Record<string, any>
): Promise<void> {
  try {
    const logRef = db.collection("securityLogs").doc();
    await logRef.set({
      eventType,
      uid,
      details,
      timestamp: Timestamp.now(),
    });

    console.log(`🔒 Security Event: ${eventType}`, {
      uid,
      details: JSON.stringify(details),
    });
  } catch (error) {
    console.error("Security log error:", error);
  }
}

// =====================================================
// Helpers
// =====================================================

function requireAuth(req: any): string {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError("unauthenticated", "Login required.");
  return uid;
}

function asTrimmedString(v: any, fieldName: string): string {
  const s = String(v ?? "").trim();
  if (!s) throw new HttpsError("invalid-argument", `${fieldName} is required.`);
  return s;
}

function requestDocId(fromUid: string, toUid: string): string {
  return `${fromUid}_${toUid}`;
}

function friendRequestNotifId(fromUid: string, toUid: string): string {
  return `fr_${toUid}_${fromUid}`;
}

async function ensureUserExists(uid: string) {
  const snap = await db.collection("users").doc(uid).get();
  if (!snap.exists) throw new HttpsError("not-found", `User not found: ${uid}`);
  return snap;
}

function isArrayContains(arr: any, uid: string): boolean {
  return Array.isArray(arr) && arr.includes(uid);
}

async function getFriendCount(tx: FirebaseFirestore.Transaction, uid: string): Promise<number> {
  const countRef = db.collection("friendCounts").doc(uid);
  const countSnap = await tx.get(countRef);
  return countSnap.exists ? (countSnap.data()?.count || 0) : 0;
}

function incrementFriendCount(tx: FirebaseFirestore.Transaction, uid: string) {
  const countRef = db.collection("friendCounts").doc(uid);
  tx.set(countRef, {count: FieldValue.increment(1), updatedAt: Timestamp.now()}, {merge: true});
}

function decrementFriendCount(tx: FirebaseFirestore.Transaction, uid: string) {
  const countRef = db.collection("friendCounts").doc(uid);
  tx.set(countRef, {count: FieldValue.increment(-1), updatedAt: Timestamp.now()}, {merge: true});
}

async function isBlockedEitherDirection(uidA: string, uidB: string): Promise<boolean> {
  const blocksRef = db.collection("userBlocks");
  const [aToB, bToA] = await Promise.all([
    blocksRef.doc(`${uidA}_${uidB}`).get(),
    blocksRef.doc(`${uidB}_${uidA}`).get(),
  ]);

  const aToBActive = aToB.exists && aToB.data()?.active !== false;
  const bToAActive = bToA.exists && bToA.data()?.active !== false;

  return aToBActive || bToAActive;
}

async function isBlockedEitherDirectionTx(
  tx: FirebaseFirestore.Transaction,
  uidA: string,
  uidB: string
): Promise<boolean> {
  const blocksRef = db.collection("userBlocks");
  const [aToB, bToA] = await Promise.all([
    tx.get(blocksRef.doc(`${uidA}_${uidB}`)),
    tx.get(blocksRef.doc(`${uidB}_${uidA}`)),
  ]);

  const aToBActive = aToB.exists && aToB.data()?.active !== false;
  const bToAActive = bToA.exists && bToA.data()?.active !== false;

  return aToBActive || bToAActive;
}

async function cleanupRelationshipForBlock(
  tx: FirebaseFirestore.Transaction,
  uid: string,
  otherUid: string,
  now: FirebaseFirestore.Timestamp
): Promise<string | null> {
  const meRef = db.collection("users").doc(uid);
  const otherRef = db.collection("users").doc(otherUid);
  const outgoingReqRef = db.collection("friendRequests").doc(requestDocId(uid, otherUid));
  const incomingReqRef = db.collection("friendRequests").doc(requestDocId(otherUid, uid));
  const outgoingNotifRef = db.collection("notifications").doc(friendRequestNotifId(uid, otherUid));
  const incomingNotifRef = db.collection("notifications").doc(friendRequestNotifId(otherUid, uid));

  const minUid = uid < otherUid ? uid : otherUid;
  const maxUid = uid < otherUid ? otherUid : uid;
  const friendshipRef = db.collection("friendships").doc(`${minUid}_${maxUid}`);

  const [meSnap, otherSnap, friendshipSnap, outgoingReqSnap, incomingReqSnap] = await Promise.all([
    tx.get(meRef),
    tx.get(otherRef),
    tx.get(friendshipRef),
    tx.get(outgoingReqRef),
    tx.get(incomingReqRef),
  ]);

  if (!meSnap.exists) throw new HttpsError("not-found", "User missing.");
  if (!otherSnap.exists) throw new HttpsError("not-found", "Target user missing.");

  const meHadFriend = isArrayContains(meSnap.data()?.friends, otherUid);
  const otherHadFriend = isArrayContains(otherSnap.data()?.friends, uid);

  tx.update(meRef, {
    friends: FieldValue.arrayRemove(otherUid),
    friendRequests: FieldValue.arrayRemove(otherUid),
    friendRequestsSent: FieldValue.arrayRemove(otherUid),
    updatedAt: now,
  });
  tx.update(otherRef, {
    friends: FieldValue.arrayRemove(uid),
    friendRequests: FieldValue.arrayRemove(uid),
    friendRequestsSent: FieldValue.arrayRemove(uid),
    updatedAt: now,
  });

  if (meHadFriend) {
    decrementFriendCount(tx, uid);
  }
  if (otherHadFriend) {
    decrementFriendCount(tx, otherUid);
  }

  let acceptedNotificationId: string | null = null;
  if (friendshipSnap.exists) {
    const friendshipData = friendshipSnap.data() || {};
    acceptedNotificationId =
      typeof friendshipData.acceptedNotificationId === "string" &&
      friendshipData.acceptedNotificationId.trim().length > 0 ?
        friendshipData.acceptedNotificationId :
        null;
    tx.update(friendshipRef, {active: false, updatedAt: now});
  }

  if (outgoingReqSnap.exists) {
    const outgoingReq = outgoingReqSnap.data() || {};
    if (outgoingReq.status === "pending" && outgoingReq.active === true) {
      tx.update(outgoingReqRef, {status: "blocked", active: false, updatedAt: now});
    }
  }

  if (incomingReqSnap.exists) {
    const incomingReq = incomingReqSnap.data() || {};
    if (incomingReq.status === "pending" && incomingReq.active === true) {
      tx.update(incomingReqRef, {status: "blocked", active: false, updatedAt: now});
    }
  }

  tx.delete(outgoingNotifRef);
  tx.delete(incomingNotifRef);

  return acceptedNotificationId;
}

type FirestoreMutationWriter = {
  set(
    documentRef: FirebaseFirestore.DocumentReference,
    data: FirebaseFirestore.PartialWithFieldValue<FirebaseFirestore.DocumentData>,
    options?: FirebaseFirestore.SetOptions
  ): void;
  update(
    documentRef: FirebaseFirestore.DocumentReference,
    data: FirebaseFirestore.UpdateData<FirebaseFirestore.DocumentData>
  ): void;
  delete(documentRef: FirebaseFirestore.DocumentReference): void;
};

type BatchOperation = {
  writes: number;
  readRefs?: FirebaseFirestore.DocumentReference[];
  apply: (
    writer: FirestoreMutationWriter,
    readSnapshots: ReadonlyMap<string, FirebaseFirestore.DocumentSnapshot>
  ) => void;
};
const MAX_ACCOUNT_DELETE_BATCH_OPERATIONS = 450;
const ACCOUNT_DELETION_RECENT_AUTH_WINDOW_SECONDS = 5 * 60;
const ACCOUNT_DELETION_CLEANUP_LEASE_MS = 2 * 60 * 1000;
const ACCOUNT_DELETION_AUTH_LEASE_MS = ACCOUNT_DELETION_CLEANUP_LEASE_MS;
const ACCOUNT_DELETION_TOMBSTONE_RETENTION_MS = 2 * 60 * 60 * 1000;
const ACCOUNT_DELETION_AUTH_RETRY_DELAYS_MS = [
  60 * 1000,
  2 * 60 * 1000,
  5 * 60 * 1000,
  15 * 60 * 1000,
  60 * 60 * 1000,
];
const ACCOUNT_DELETION_JOB_COLLECTION = "accountDeletionJobs";
const ACCOUNT_DELETION_RETRY_BATCH_SIZE = 20;

type AccountDeletionState = "cleanup_in_progress" | "auth_pending" | "completed";

type UserUpdateEntry = {
  ref: FirebaseFirestore.DocumentReference;
  data: Record<string, unknown>;
  readRef?: FirebaseFirestore.DocumentReference;
};

type PreparedAccountDeletionJob = {
  ref: FirebaseFirestore.DocumentReference;
  state: AccountDeletionState;
  cleanedUserDocs: number;
  deletedDocs: number;
  authRetryCount: number;
  clientPendingKey: string;
  canContinueAuth: boolean;
  leaseOwner: string | null;
};

type AccountDeletionProcessResult = {
  status: "completed" | "auth_pending";
  cleanedUserDocs: number;
  deletedDocs: number;
  clientPendingKey: string;
};

function mergeUserUpdate(
  updates: Map<string, UserUpdateEntry>,
  ref: FirebaseFirestore.DocumentReference,
  data: Record<string, unknown>
) {
  const existing = updates.get(ref.path);
  if (existing) {
    existing.data = {...existing.data, ...data};
    return;
  }

  updates.set(ref.path, {ref, data: {...data}});
}

function asNonEmptyStringOrNull(value: unknown): string | null {
  return typeof value === "string" && value.trim().length > 0 ? value : null;
}

function createAccountDeletionPendingKey(): string {
  return db.collection(ACCOUNT_DELETION_JOB_COLLECTION).doc().id;
}

function createAccountDeletionLeaseOwner(prefix: string): string {
  return `${prefix}:${createAccountDeletionPendingKey()}`;
}

async function commitBatchOperations(
  operations: BatchOperation[],
  cleanupJob: PreparedAccountDeletionJob
): Promise<{committedAll: boolean; job: PreparedAccountDeletionJob}> {
  let i = 0;
  let currentJob = cleanupJob;

  while (i < operations.length) {
    const chunk: BatchOperation[] = [];
    let writeCount = 0;

    while (i < operations.length) {
      const operation = operations[i];
      if (writeCount > 0 &&
          writeCount + operation.writes > MAX_ACCOUNT_DELETE_BATCH_OPERATIONS) {
        break;
      }

      chunk.push(operation);
      writeCount += operation.writes;
      i += 1;
    }

    const chunkResult = await db.runTransaction(async (tx) => {
      const now = Timestamp.now();
      const snap = await tx.get(currentJob.ref);
      const raw = snap.data() || {};
      const state = normalizeAccountDeletionState(raw.state);
      const leaseUntil = asTimestampOrNull(raw.leaseUntil);
      const preparedJob: PreparedAccountDeletionJob = {
        ref: currentJob.ref,
        state,
        cleanedUserDocs: asNumberOrZero(raw.cleanedUserDocs),
        deletedDocs: asNumberOrZero(raw.deletedDocs),
        authRetryCount: asNumberOrZero(raw.authRetryCount),
        clientPendingKey:
          asNonEmptyStringOrNull(raw.clientPendingKey) || currentJob.clientPendingKey,
        canContinueAuth: false,
        leaseOwner: null,
      };

      if (state !== "cleanup_in_progress" ||
          asNonEmptyStringOrNull(raw.leaseOwner) !== currentJob.leaseOwner ||
          !leaseUntil ||
          leaseUntil.toMillis() <= now.toMillis()) {
        return {committed: false, job: preparedJob};
      }

      const readSnapshots = new Map<string, FirebaseFirestore.DocumentSnapshot>();
      for (const operation of chunk) {
        for (const readRef of operation.readRefs || []) {
          if (!readSnapshots.has(readRef.path)) {
            readSnapshots.set(readRef.path, await tx.get(readRef));
          }
        }
      }

      for (const operation of chunk) {
        operation.apply(tx, readSnapshots);
      }

      tx.set(currentJob.ref, {
        updatedAt: now,
        leaseUntil: Timestamp.fromMillis(now.toMillis() + ACCOUNT_DELETION_CLEANUP_LEASE_MS),
      }, {merge: true});

      return {
        committed: true,
        job: {
          ...preparedJob,
          state: "cleanup_in_progress" as const,
          leaseOwner: currentJob.leaseOwner,
        },
      };
    });

    currentJob = chunkResult.job;
    if (!chunkResult.committed) {
      return {committedAll: false, job: currentJob};
    }
  }

  return {committedAll: true, job: currentJob};
}

async function collectDeletionRefs(
  collectionName: string,
  fieldName: string,
  value: string,
  refsToDelete: Map<string, FirebaseFirestore.DocumentReference>
): Promise<void> {
  const snapshot = await db.collection(collectionName).where(fieldName, "==", value).get();
  for (const doc of snapshot.docs) {
    refsToDelete.set(doc.ref.path, doc.ref);
  }
}

async function collectUserArrayRemovalUpdates(
  fieldName: "friends" | "friendRequests" | "friendRequestsSent",
  uid: string,
  now: FirebaseFirestore.Timestamp,
  updates: Map<string, UserUpdateEntry>
): Promise<void> {
  const snapshot = await db.collection("users").where(fieldName, "array-contains", uid).get();

  for (const doc of snapshot.docs) {
    mergeUserUpdate(updates, doc.ref, {
      [fieldName]: FieldValue.arrayRemove(uid),
      updatedAt: now,
    });
  }
}

async function collectUserSubcollectionRefs(
  userRef: FirebaseFirestore.DocumentReference,
  collectionName: string,
  refsToDelete: Map<string, FirebaseFirestore.DocumentReference>
): Promise<void> {
  const snapshot = await userRef.collection(collectionName).get();
  for (const doc of snapshot.docs) {
    refsToDelete.set(doc.ref.path, doc.ref);
  }
}

async function collectFriendCountDecrements(
  uid: string,
  now: FirebaseFirestore.Timestamp,
  updates: Map<string, UserUpdateEntry>
): Promise<void> {
  const snapshot = await db.collection("users").where("friends", "array-contains", uid).get();

  for (const doc of snapshot.docs) {
    const countRef = db.collection("friendCounts").doc(doc.id);
    updates.set(doc.id, {
      ref: countRef,
      data: {
        count: FieldValue.increment(-1),
        updatedAt: now,
      },
      readRef: doc.ref,
    });
  }
}

function getAccountDeletionJobRef(uid: string): FirebaseFirestore.DocumentReference {
  return db.collection(ACCOUNT_DELETION_JOB_COLLECTION).doc(uid);
}

function asTimestampOrNull(value: unknown): FirebaseFirestore.Timestamp | null {
  return value instanceof Timestamp ? value : null;
}

function asNumberOrZero(value: unknown): number {
  return typeof value === "number" && Number.isFinite(value) ? value : 0;
}

function normalizeAccountDeletionState(value: unknown): AccountDeletionState {
  switch (value) {
  case "auth_pending":
  case "completed":
    return value;
  default:
    return "cleanup_in_progress";
  }
}

async function assertNoAccountDeletionMutationInProgress(
  tx: FirebaseFirestore.Transaction,
  ...uids: string[]
): Promise<void> {
  const uniqueUids = [...new Set(uids)];
  const jobSnaps = await Promise.all(
    uniqueUids.map((uid) => tx.get(getAccountDeletionJobRef(uid)))
  );

  for (const jobSnap of jobSnaps) {
    if (!jobSnap.exists) {
      continue;
    }

    const state = normalizeAccountDeletionState(jobSnap.data()?.state);
    if (state === "cleanup_in_progress" || state === "auth_pending" || state === "completed") {
      throw new HttpsError("failed-precondition", "Account deletion in progress");
    }
  }
}

function getAccountDeletionAuthRetryAt(
  retryCount: number,
  now: FirebaseFirestore.Timestamp
): FirebaseFirestore.Timestamp {
  const index = Math.min(
    Math.max(retryCount, 1) - 1,
    ACCOUNT_DELETION_AUTH_RETRY_DELAYS_MS.length - 1
  );
  return Timestamp.fromMillis(now.toMillis() + ACCOUNT_DELETION_AUTH_RETRY_DELAYS_MS[index]);
}

function requireRecentAccountDeletionAuth(req: any): FirebaseFirestore.Timestamp {
  const authTimeSec = Number(req.auth?.token?.auth_time);

  if (!Number.isFinite(authTimeSec) || authTimeSec <= 0) {
    throw new HttpsError("failed-precondition", "Recent login required.");
  }

  const nowSec = Math.floor(Date.now() / 1000);
  if (nowSec - authTimeSec > ACCOUNT_DELETION_RECENT_AUTH_WINDOW_SECONDS) {
    throw new HttpsError("failed-precondition", "Recent login required.");
  }

  return Timestamp.fromMillis(authTimeSec * 1000);
}

function buildAccountDeletionProcessResult(
  status: AccountDeletionProcessResult["status"],
  job: PreparedAccountDeletionJob
): AccountDeletionProcessResult {
  return {
    status,
    cleanedUserDocs: job.cleanedUserDocs,
    deletedDocs: job.deletedDocs,
    clientPendingKey: job.clientPendingKey,
  };
}

async function prepareAccountDeletionJob(
  uid: string,
  recentAuthAt: FirebaseFirestore.Timestamp
): Promise<PreparedAccountDeletionJob> {
  const jobRef = getAccountDeletionJobRef(uid);

  return db.runTransaction(async (tx) => {
    const now = Timestamp.now();
    const snap = await tx.get(jobRef);
    const raw = snap.data() || {};
    const state = normalizeAccountDeletionState(raw.state);
    const clientPendingKey =
      asNonEmptyStringOrNull(raw.clientPendingKey) || createAccountDeletionPendingKey();

    if (state === "auth_pending" || state === "completed") {
      if (!asNonEmptyStringOrNull(raw.clientPendingKey)) {
        tx.set(jobRef, {clientPendingKey, updatedAt: now}, {merge: true});
      }
      return {
        ref: jobRef,
        state,
        cleanedUserDocs: asNumberOrZero(raw.cleanedUserDocs),
        deletedDocs: asNumberOrZero(raw.deletedDocs),
        authRetryCount: asNumberOrZero(raw.authRetryCount),
        clientPendingKey,
        canContinueAuth: false,
        leaseOwner: null,
      };
    }

    const leaseUntil = asTimestampOrNull(raw.leaseUntil);
    if (leaseUntil && leaseUntil.toMillis() > now.toMillis()) {
      throw new HttpsError("aborted", "Account deletion is already in progress.");
    }

    const leaseOwner = createAccountDeletionLeaseOwner("cleanup");
    tx.set(jobRef, {
      uid,
      state: "cleanup_in_progress",
      clientPendingKey,
      requestedAt: asTimestampOrNull(raw.requestedAt) || now,
      recentAuthAt,
      updatedAt: now,
      leaseUntil: Timestamp.fromMillis(now.toMillis() + ACCOUNT_DELETION_CLEANUP_LEASE_MS),
      leaseOwner,
      nextRetryAt: FieldValue.delete(),
      lastErrorStage: FieldValue.delete(),
      lastErrorCode: FieldValue.delete(),
      lastErrorMessage: FieldValue.delete(),
    }, {merge: true});

    return {
      ref: jobRef,
      state: "cleanup_in_progress",
      cleanedUserDocs: asNumberOrZero(raw.cleanedUserDocs),
      deletedDocs: asNumberOrZero(raw.deletedDocs),
      authRetryCount: asNumberOrZero(raw.authRetryCount),
      clientPendingKey,
      canContinueAuth: false,
      leaseOwner,
    };
  });
}

async function acquireAccountDeletionAuthJob(
  jobRef: FirebaseFirestore.DocumentReference,
  leaseSource: "callable" | "retry_worker"
): Promise<PreparedAccountDeletionJob> {
  return db.runTransaction(async (tx) => {
    const now = Timestamp.now();
    const snap = await tx.get(jobRef);
    const raw = snap.data() || {};
    const state = normalizeAccountDeletionState(raw.state);
    const clientPendingKey =
      asNonEmptyStringOrNull(raw.clientPendingKey) || createAccountDeletionPendingKey();

    if (!asNonEmptyStringOrNull(raw.clientPendingKey)) {
      tx.set(jobRef, {clientPendingKey, updatedAt: now}, {merge: true});
    }

    const job: PreparedAccountDeletionJob = {
      ref: jobRef,
      state,
      cleanedUserDocs: asNumberOrZero(raw.cleanedUserDocs),
      deletedDocs: asNumberOrZero(raw.deletedDocs),
      authRetryCount: asNumberOrZero(raw.authRetryCount),
      clientPendingKey,
      canContinueAuth: false,
      leaseOwner: null,
    };

    if (state === "completed") {
      return job;
    }

    if (state !== "auth_pending") {
      throw new HttpsError("aborted", "Account deletion auth is not ready.");
    }

    const nextRetryAt = asTimestampOrNull(raw.nextRetryAt);
    if (nextRetryAt && nextRetryAt.toMillis() > now.toMillis()) {
      return job;
    }

    const leaseUntil = asTimestampOrNull(raw.leaseUntil);
    if (leaseUntil && leaseUntil.toMillis() > now.toMillis()) {
      return job;
    }

    const leaseOwner = createAccountDeletionLeaseOwner(`${leaseSource}_auth`);
    tx.set(jobRef, {
      updatedAt: now,
      leaseUntil: Timestamp.fromMillis(now.toMillis() + ACCOUNT_DELETION_AUTH_LEASE_MS),
      leaseOwner,
    }, {merge: true});

    return {
      ...job,
      canContinueAuth: true,
      leaseOwner,
    };
  });
}

async function buildAccountDeletionCleanupPlan(
  uid: string
): Promise<{
  operations: BatchOperation[];
  cleanedUserDocs: number;
  deletedDocs: number;
}> {
  const now = Timestamp.now();
  const refsToDelete = new Map<string, FirebaseFirestore.DocumentReference>();
  const userUpdates = new Map<string, UserUpdateEntry>();
  const friendCountUpdates = new Map<string, UserUpdateEntry>();
  const userRef = db.collection("users").doc(uid);

  await Promise.all([
    collectDeletionRefs("friendRequests", "fromUid", uid, refsToDelete),
    collectDeletionRefs("friendRequests", "toUid", uid, refsToDelete),
    collectDeletionRefs("friendships", "aUid", uid, refsToDelete),
    collectDeletionRefs("friendships", "bUid", uid, refsToDelete),
    collectDeletionRefs("notifications", "fromUid", uid, refsToDelete),
    collectDeletionRefs("notifications", "toUid", uid, refsToDelete),
    collectUserArrayRemovalUpdates("friends", uid, now, userUpdates),
    collectFriendCountDecrements(uid, now, friendCountUpdates),
    collectUserArrayRemovalUpdates("friendRequests", uid, now, userUpdates),
    collectUserArrayRemovalUpdates("friendRequestsSent", uid, now, userUpdates),
    collectUserSubcollectionRefs(userRef, "workoutRecords", refsToDelete),
    collectUserSubcollectionRefs(userRef, "dailySummaries", refsToDelete),
    collectUserSubcollectionRefs(userRef, "notifications", refsToDelete),
  ]);

  refsToDelete.set(db.collection("friendCounts").doc(uid).path, db.collection("friendCounts").doc(uid));
  refsToDelete.set(userRef.path, userRef);

  const operations: BatchOperation[] = [];

  for (const {ref, data} of userUpdates.values()) {
    const friendCountUpdate = friendCountUpdates.get(ref.id);

    if (friendCountUpdate) {
      friendCountUpdates.delete(ref.id);
      const friendRef = friendCountUpdate.readRef || ref;
      operations.push({
        writes: 2,
        readRefs: [friendRef],
        apply: (batch, readSnapshots) => {
          batch.update(
            ref,
            data as FirebaseFirestore.UpdateData<FirebaseFirestore.DocumentData>
          );
          const friendSnap = readSnapshots.get(friendRef.path);
          if (isArrayContains(friendSnap?.data()?.friends, uid)) {
            batch.set(friendCountUpdate.ref, friendCountUpdate.data, {merge: true});
          }
        },
      });
      continue;
    }

    operations.push({
      writes: 1,
      apply: (batch) => {
        batch.update(
          ref,
          data as FirebaseFirestore.UpdateData<FirebaseFirestore.DocumentData>
        );
      },
    });
  }

  for (const {ref, data} of friendCountUpdates.values()) {
    const friendRef = db.collection("users").doc(ref.id);
    operations.push({
      writes: 1,
      readRefs: [friendRef],
      apply: (batch, readSnapshots) => {
        const friendSnap = readSnapshots.get(friendRef.path);
        if (isArrayContains(friendSnap?.data()?.friends, uid)) {
          batch.set(ref, data, {merge: true});
        }
      },
    });
  }

  for (const ref of refsToDelete.values()) {
    operations.push({
      writes: 1,
      apply: (batch) => {
        batch.delete(ref);
      },
    });
  }

  const cleanedUserDocs = userUpdates.size + friendCountUpdates.size;
  const deletedDocs = refsToDelete.size;

  return {operations, cleanedUserDocs, deletedDocs};
}

async function completeAccountDeletionCleanup(
  job: PreparedAccountDeletionJob,
  recentAuthAt: FirebaseFirestore.Timestamp,
  cleanedUserDocs: number,
  deletedDocs: number
): Promise<{job: PreparedAccountDeletionJob; transitioned: boolean}> {
  if (!job.leaseOwner) {
    return {job, transitioned: false};
  }

  return db.runTransaction(async (tx) => {
    const now = Timestamp.now();
    const snap = await tx.get(job.ref);
    const raw = snap.data() || {};
    const state = normalizeAccountDeletionState(raw.state);
    const leaseUntil = asTimestampOrNull(raw.leaseUntil);
    const currentJob: PreparedAccountDeletionJob = {
      ref: job.ref,
      state,
      cleanedUserDocs: asNumberOrZero(raw.cleanedUserDocs),
      deletedDocs: asNumberOrZero(raw.deletedDocs),
      authRetryCount: asNumberOrZero(raw.authRetryCount),
      clientPendingKey:
        asNonEmptyStringOrNull(raw.clientPendingKey) || job.clientPendingKey,
      canContinueAuth: false,
      leaseOwner: null,
    };

    if (state !== "cleanup_in_progress" ||
        asNonEmptyStringOrNull(raw.leaseOwner) !== job.leaseOwner ||
        !leaseUntil ||
        leaseUntil.toMillis() <= now.toMillis()) {
      return {job: currentJob, transitioned: false};
    }

    tx.set(job.ref, {
      state: "auth_pending",
      recentAuthAt,
      cleanedUserDocs,
      deletedDocs,
      updatedAt: now,
      cleanupCompletedAt: now,
      nextRetryAt: now,
      authRetryCount: 0,
      leaseUntil: FieldValue.delete(),
      leaseOwner: FieldValue.delete(),
      lastErrorStage: FieldValue.delete(),
      lastErrorCode: FieldValue.delete(),
      lastErrorMessage: FieldValue.delete(),
    }, {merge: true});

    return {
      job: {
        ...currentJob,
        state: "auth_pending",
        cleanedUserDocs,
        deletedDocs,
        authRetryCount: 0,
      },
      transitioned: true,
    };
  });
}

async function markAccountDeletionCompleted(
  job: PreparedAccountDeletionJob
): Promise<AccountDeletionProcessResult["status"]> {
  if (!job.leaseOwner) {
    return "auth_pending";
  }

  return db.runTransaction(async (tx) => {
    const snap = await tx.get(job.ref);
    const raw = snap.data() || {};
    const state = normalizeAccountDeletionState(raw.state);

    if (state === "completed") {
      return "completed";
    }

    if (state !== "auth_pending" ||
        asNonEmptyStringOrNull(raw.leaseOwner) !== job.leaseOwner) {
      return "auth_pending";
    }

    const now = Timestamp.now();
    tx.set(job.ref, {
      state: "completed",
      updatedAt: now,
      completedAt: now,
      nextRetryAt: FieldValue.delete(),
      leaseUntil: FieldValue.delete(),
      leaseOwner: FieldValue.delete(),
      lastErrorStage: FieldValue.delete(),
      lastErrorCode: FieldValue.delete(),
      lastErrorMessage: FieldValue.delete(),
    }, {merge: true});

    return "completed";
  });
}

async function scheduleAccountDeletionAuthRetry(
  job: PreparedAccountDeletionJob,
  retryCount: number,
  error: any
): Promise<AccountDeletionProcessResult["status"]> {
  if (!job.leaseOwner) {
    return "auth_pending";
  }

  return db.runTransaction(async (tx) => {
    const snap = await tx.get(job.ref);
    const raw = snap.data() || {};
    const state = normalizeAccountDeletionState(raw.state);

    if (state === "completed") {
      return "completed";
    }

    if (state !== "auth_pending" ||
        asNonEmptyStringOrNull(raw.leaseOwner) !== job.leaseOwner) {
      return "auth_pending";
    }

    const now = Timestamp.now();
    tx.set(job.ref, {
      state: "auth_pending",
      authRetryCount: retryCount,
      updatedAt: now,
      nextRetryAt: getAccountDeletionAuthRetryAt(retryCount, now),
      lastErrorStage: "auth",
      lastErrorCode: String(error?.code || "unknown"),
      lastErrorMessage: error?.message || "Unknown error",
      leaseUntil: FieldValue.delete(),
      leaseOwner: FieldValue.delete(),
    }, {merge: true});

    return "auth_pending";
  });
}

async function disableAccountDeletionAuthUser(uid: string): Promise<boolean> {
  try {
    await getAuth().updateUser(uid, {disabled: true});
    return true;
  } catch (error: any) {
    if (error?.code === "auth/user-not-found") {
      return false;
    }
    throw error;
  }
}

async function finalizeAccountDeletionAuth(
  uid: string,
  job: PreparedAccountDeletionJob
): Promise<AccountDeletionProcessResult> {
  let authDeleted = false;
  let retryError: any = null;

  try {
    await getAuth().deleteUser(uid);
    authDeleted = true;
  } catch (error: any) {
    if (error?.code === "auth/user-not-found") {
      authDeleted = true;
    } else {
      retryError = error;

      try {
        const authBlocked = await disableAccountDeletionAuthUser(uid);
        if (!authBlocked) {
          authDeleted = true;
        }
      } catch (disableError: any) {
        retryError = disableError;
      }
    }
  }

  if (!authDeleted) {
    const retryCount = job.authRetryCount + 1;
    const status = await scheduleAccountDeletionAuthRetry(job, retryCount, retryError);
    return buildAccountDeletionProcessResult(status, job);
  }

  try {
    const status = await markAccountDeletionCompleted(job);
    return buildAccountDeletionProcessResult(status, job);
  } catch (error: any) {
    await logSecurityEvent("delete_account_completion_marker_failed", uid, {
      error: error?.message || "Unknown error",
    });
    return buildAccountDeletionProcessResult("auth_pending", job);
  }
}

async function continueAccountDeletionJob(
  uid: string,
  recentAuthAt: FirebaseFirestore.Timestamp,
  job: PreparedAccountDeletionJob,
  authLeaseSource: "callable" | "retry_worker"
): Promise<AccountDeletionProcessResult> {
  let currentJob = job;

  if (currentJob.state === "completed") {
    return buildAccountDeletionProcessResult("completed", currentJob);
  }

  if (currentJob.state === "cleanup_in_progress") {
    const cleanupPlan = await buildAccountDeletionCleanupPlan(uid);
    const cleanupCommitResult = await commitBatchOperations(cleanupPlan.operations, currentJob);
    currentJob = cleanupCommitResult.job;

    if (!cleanupCommitResult.committedAll) {
      return buildAccountDeletionProcessResult(
        currentJob.state === "completed" ? "completed" : "auth_pending",
        currentJob
      );
    }

    const cleanupResult = await completeAccountDeletionCleanup(
      currentJob,
      recentAuthAt,
      cleanupPlan.cleanedUserDocs,
      cleanupPlan.deletedDocs
    );
    currentJob = cleanupResult.job;

    if (!cleanupResult.transitioned) {
      return buildAccountDeletionProcessResult(
        currentJob.state === "completed" ? "completed" : "auth_pending",
        currentJob
      );
    }
  }

  currentJob = await acquireAccountDeletionAuthJob(currentJob.ref, authLeaseSource);

  if (currentJob.state === "completed") {
    return buildAccountDeletionProcessResult("completed", currentJob);
  }

  if (!currentJob.canContinueAuth) {
    return buildAccountDeletionProcessResult("auth_pending", currentJob);
  }

  return finalizeAccountDeletionAuth(uid, currentJob);
}

// =====================================================
// 0) deleteMyAccountData - recent-login + retry-safe cleanup
// =====================================================
export const deleteMyAccountData = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [maxGeneralOpsPerMinute],
  },
  async (req) => {
    const uid = requireAuth(req);

    try {
      await checkRateLimit(uid, "deleteAccountData");
      const recentAuthAt = requireRecentAccountDeletionAuth(req);
      const job = await prepareAccountDeletionJob(uid, recentAuthAt);
      const result = await continueAccountDeletionJob(uid, recentAuthAt, job, "callable");
      return {
        ok: true,
        status: result.status,
        cleanedUserDocs: result.cleanedUserDocs,
        deletedDocs: result.deletedDocs,
        pendingKey: result.clientPendingKey,
      };
    } catch (error: any) {
      await logSecurityEvent("delete_account_data_failed", uid, {
        error: error?.message || "Unknown error",
      });

      if (error instanceof HttpsError) {
        throw error;
      }

      throw new HttpsError("internal", "Failed to clean up account data.");
    }
  }
);

export const getAccountDeletionRecoveryState = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
  },
  async (req) => {
    const authedUid = req.auth?.uid;
    const uid = authedUid || asTrimmedString(req.data?.uid, "uid");
    const pendingKey = authedUid ? null :
      asTrimmedString(req.data?.pendingKey, "pendingKey");

    const snap = await getAccountDeletionJobRef(uid).get();
    if (!snap.exists) {
      return {ok: true, status: "none"};
    }

    const raw = snap.data() || {};
    const storedPendingKey = asNonEmptyStringOrNull(raw.clientPendingKey);
    if (!authedUid && storedPendingKey != pendingKey) {
      return {ok: true, status: "none"};
    }

    return {
      ok: true,
      status: normalizeAccountDeletionState(raw.state),
      pendingKey: storedPendingKey,
    };
  }
);

export const retryPendingAccountDeletionJobs = onSchedule(
  {region: "us-central1", schedule: "* * * * *"},
  async () => {
    const now = Timestamp.now();
    const tombstoneCutoff = Timestamp.fromMillis(
      now.toMillis() - ACCOUNT_DELETION_TOMBSTONE_RETENTION_MS
    );
    const [retrySnapshot, stalledCleanupSnapshot] = await Promise.all([
      db.collection(ACCOUNT_DELETION_JOB_COLLECTION)
        .where("nextRetryAt", "<=", now)
        .limit(ACCOUNT_DELETION_RETRY_BATCH_SIZE)
        .get(),
      db.collection(ACCOUNT_DELETION_JOB_COLLECTION)
        .where("leaseUntil", "<=", now)
        .limit(ACCOUNT_DELETION_RETRY_BATCH_SIZE)
        .get(),
    ]);

    const jobDocs = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
    for (const doc of retrySnapshot.docs) {
      jobDocs.set(doc.id, doc);
    }
    for (const doc of stalledCleanupSnapshot.docs) {
      jobDocs.set(doc.id, doc);
    }

    for (const doc of jobDocs.values()) {
      const raw = doc.data() || {};
      const state = normalizeAccountDeletionState(raw.state);
      if (state !== "cleanup_in_progress" && state !== "auth_pending") {
        continue;
      }

      const uid = String(raw.uid || doc.id);
      const recentAuthAt = asTimestampOrNull(raw.recentAuthAt) || now;

      try {
        const job = state === "cleanup_in_progress" ?
          await prepareAccountDeletionJob(uid, recentAuthAt) :
          {
            ref: doc.ref,
            state: "auth_pending" as const,
            cleanedUserDocs: asNumberOrZero(raw.cleanedUserDocs),
            deletedDocs: asNumberOrZero(raw.deletedDocs),
            authRetryCount: asNumberOrZero(raw.authRetryCount),
            clientPendingKey:
              asNonEmptyStringOrNull(raw.clientPendingKey) ||
              createAccountDeletionPendingKey(),
            canContinueAuth: false,
            leaseOwner: null,
          };

        await continueAccountDeletionJob(uid, recentAuthAt, job, "retry_worker");
      } catch (error: any) {
        if (error instanceof HttpsError && error.code === "aborted") {
          continue;
        }

        await logSecurityEvent("delete_account_auth_retry_failed", uid, {
          error: error?.message || "Unknown error",
        });
      }
    }

    const completedSnapshot = await db.collection(ACCOUNT_DELETION_JOB_COLLECTION)
      .where("completedAt", "<=", tombstoneCutoff)
      .limit(ACCOUNT_DELETION_RETRY_BATCH_SIZE)
      .get();

    for (const doc of completedSnapshot.docs) {
      if (normalizeAccountDeletionState(doc.data()?.state) !== "completed") {
        continue;
      }

      await doc.ref.delete();
    }
  }
);

export const submitUserReport = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [maxGeneralOpsPerMinute],
  },
  async (req) => {
    const reporterUid = requireAuth(req);

    try {
      await checkRateLimit(reporterUid, "submitUserReport");

      const targetUid = asTrimmedString(req.data?.targetUid, "targetUid");
      const reason = asTrimmedString(req.data?.reason, "reason");
      const details = typeof req.data?.details === "string" ? req.data.details.trim() : "";

      if (targetUid === reporterUid) {
        throw new HttpsError("failed-precondition", "Cannot report yourself.");
      }

      await ensureUserExists(targetUid);

      const now = Timestamp.now();
      const reportRef = db.collection("userReports").doc();

      await reportRef.set({
        reportId: reportRef.id,
        reporterUid,
        targetUid,
        reason,
        details,
        status: "pending",
        createdAt: now,
        updatedAt: now,
      });

      await logSecurityEvent("user_report_submitted", reporterUid, {
        targetUid,
        success: true,
      });

      return {ok: true, reportId: reportRef.id};
    } catch (error: any) {
      await logSecurityEvent("submit_user_report_failed", reporterUid, {
        targetUid: req.data?.targetUid,
        error: error.message || "Unknown error",
      });
      throw error;
    }
  }
);

export const sendFriendRequest = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [
      maxFriendRequestsPerMinute,
      maxFriendRemovalsPerMinute,
      maxGeneralOpsPerMinute,
    ],
  },
  async (req) => {
    const fromUid = requireAuth(req);

    try {
      // 🔒 新規: 発信元チェック
      InputValidator.validateOrigin(req);

      // 🔒 新規: ユーザー停止チェック
      await AnomalyDetector.checkUserSuspension(fromUid);

      // 🔒 新規: IPレート制限
      await IPRateLimiter.checkIPRateLimit(req);

      await checkRateLimit(fromUid, "sendFriendRequest");

      // 🔒 新規: スパム行動検知
      await AnomalyDetector.detectSpamBehavior(fromUid, "sendFriendRequest");

      // 🔒 新規: 厳密な入力検証
      const toUid = InputValidator.validateUid(req.data?.toUid, "toUid");

      if (toUid === fromUid) {
        throw new HttpsError("failed-precondition", "Cannot request yourself.");
      }

      if (toUid.length < 20 || toUid.length > 128) {
        throw new HttpsError("invalid-argument", "Invalid toUid format.");
      }

      await ensureUserExists(toUid);

      if (await isBlockedEitherDirection(fromUid, toUid)) {
        throw new HttpsError("failed-precondition", "Cannot interact with this user.");
      }

      const now = Timestamp.now();
      const reqId = requestDocId(fromUid, toUid);
      const notifId = friendRequestNotifId(fromUid, toUid);

      const fromRef = db.collection("users").doc(fromUid);
      const toRef = db.collection("users").doc(toUid);
      const frRef = db.collection("friendRequests").doc(reqId);
      const notifRef = db.collection("notifications").doc(notifId);

      await db.runTransaction(async (tx) => {
        await assertNoAccountDeletionMutationInProgress(tx, fromUid, toUid);

        if (await isBlockedEitherDirectionTx(tx, fromUid, toUid)) {
          throw new HttpsError("failed-precondition", "Cannot interact with this user.");
        }

        const [fromSnap, toSnap, frSnap] = await Promise.all([
          tx.get(fromRef),
          tx.get(toRef),
          tx.get(frRef),
        ]);

        if (!fromSnap.exists) throw new HttpsError("not-found", "Sender user missing.");
        if (!toSnap.exists) throw new HttpsError("not-found", "Receiver user missing.");

        const fromData = fromSnap.data() || {};
        const toData = toSnap.data() || {};

        const fromRequestsSent = fromData.friendRequestsSent || [];
        const toRequests = toData.friendRequests || [];

        if (fromRequestsSent.length >= 60) {
          throw new HttpsError("failed-precondition", "あなたのフレンド申請数が上限に達しています");
        }

        if (toRequests.length >= 60) {
          throw new HttpsError("failed-precondition", "相手のフレンド申請数が上限に達しています");
        }

        if (isArrayContains(fromData.friends, toUid) || isArrayContains(toData.friends, fromUid)) {
          throw new HttpsError("failed-precondition", "Already friends.");
        }

        const reverseId = requestDocId(toUid, fromUid);
        const reverseRef = db.collection("friendRequests").doc(reverseId);
        const reverseSnap = await tx.get(reverseRef);
        if (reverseSnap.exists) {
          const st = reverseSnap.data()?.status;
          const active = reverseSnap.data()?.active;
          if (st === "pending" && active === true) {
            throw new HttpsError("failed-precondition", "They already requested you. Please accept their request.");
          }
        }

        if (frSnap.exists) {
          const d = frSnap.data() || {};
          if (d.status === "pending" && d.active === true) {
            throw new HttpsError("already-exists", "Friend request already pending.");
          }
        }

        tx.update(fromRef, {friendRequestsSent: FieldValue.arrayUnion(toUid)});
        tx.update(toRef, {friendRequests: FieldValue.arrayUnion(fromUid)});

        tx.set(frRef, {
          fromUid,
          toUid,
          status: "pending",
          active: true,
          notifId,
          createdAt: frSnap.exists ? frSnap.data()?.createdAt ?? now : now,
          updatedAt: now,
        }, {merge: true});

        tx.set(notifRef, {
          toUid,
          fromUid,
          type: "friend_request",
          requestId: reqId,
          active: true,
          read: false,
          createdAt: now,
          updatedAt: now,
        }, {merge: true});
      });

      await SecurityAuditor.logDetailedEvent("friend_request_sent", fromUid, {
        toUid,
        success: true},
      "low"
      );

      return {ok: true, requestId: reqId, notifId};
    } catch (error: any) {
      await SecurityAuditor.logDetailedEvent(
        "friend_request_failed",
        fromUid,
        {toUid: req.data?.toUid, error: error.message},
        "medium"
      );
      throw error;
    }
  }
);

// =====================================================
// 2) cancelFriendRequest - セキュリティ強化版
// =====================================================
export const cancelFriendRequest = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [maxGeneralOpsPerMinute],
  },
  async (req) => {
    const fromUid = requireAuth(req);

    try {
      await checkRateLimit(fromUid, "cancelFriendRequest");

      const toUid = asTrimmedString(req.data?.toUid, "toUid");

      if (toUid === fromUid) {
        throw new HttpsError("failed-precondition", "Invalid toUid.");
      }

      const now = Timestamp.now();
      const reqId = requestDocId(fromUid, toUid);
      const frRef = db.collection("friendRequests").doc(reqId);
      const fromRef = db.collection("users").doc(fromUid);
      const toRef = db.collection("users").doc(toUid);

      await db.runTransaction(async (tx) => {
        const [frSnap, fromSnap, toSnap] = await Promise.all([
          tx.get(frRef),
          tx.get(fromRef),
          tx.get(toRef),
        ]);

        if (!fromSnap.exists) throw new HttpsError("not-found", "Sender user missing.");
        if (!toSnap.exists) throw new HttpsError("not-found", "Receiver user missing.");

        if (!frSnap.exists) {
          tx.update(fromRef, {friendRequestsSent: FieldValue.arrayRemove(toUid)});
          tx.update(toRef, {friendRequests: FieldValue.arrayRemove(fromUid)});
          return;
        }

        const fr = frSnap.data() || {};
        if (fr.fromUid !== fromUid || fr.toUid !== toUid) {
          throw new HttpsError("permission-denied", "Not allowed.");
        }
        if (fr.status !== "pending" || fr.active !== true) {
          tx.update(fromRef, {friendRequestsSent: FieldValue.arrayRemove(toUid)});
          tx.update(toRef, {friendRequests: FieldValue.arrayRemove(fromUid)});
          return;
        }

        const notifId = fr.notifId || friendRequestNotifId(fromUid, toUid);
        const notifRef = db.collection("notifications").doc(String(notifId));

        tx.update(frRef, {status: "canceled", active: false, updatedAt: now});
        tx.update(fromRef, {friendRequestsSent: FieldValue.arrayRemove(toUid)});
        tx.update(toRef, {friendRequests: FieldValue.arrayRemove(fromUid)});
        tx.delete(notifRef);
      });

      await logSecurityEvent("friend_request_canceled", fromUid, {
        toUid,
        success: true,
      });

      return {ok: true};
    } catch (error: any) {
      await logSecurityEvent("cancel_friend_request_failed", fromUid, {
        toUid: req.data?.toUid,
        error: error.message || "Unknown error",
      });
      throw error;
    }
  }
);

// =====================================================
// 3) denyFriendRequest - セキュリティ強化版
// =====================================================
export const denyFriendRequest = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [maxGeneralOpsPerMinute],
  },
  async (req) => {
    const toUid = requireAuth(req);

    try {
      await checkRateLimit(toUid, "denyFriendRequest");

      const fromUid = asTrimmedString(req.data?.fromUid, "fromUid");

      if (fromUid === toUid) {
        throw new HttpsError("failed-precondition", "Invalid fromUid.");
      }

      const now = Timestamp.now();
      const reqId = requestDocId(fromUid, toUid);
      const frRef = db.collection("friendRequests").doc(reqId);
      const fromRef = db.collection("users").doc(fromUid);
      const toRef = db.collection("users").doc(toUid);

      await db.runTransaction(async (tx) => {
        const [frSnap, fromSnap, toSnap] = await Promise.all([
          tx.get(frRef),
          tx.get(fromRef),
          tx.get(toRef),
        ]);

        if (!fromSnap.exists) throw new HttpsError("not-found", "Sender user missing.");
        if (!toSnap.exists) throw new HttpsError("not-found", "Receiver user missing.");

        if (!frSnap.exists) {
          tx.update(fromRef, {friendRequestsSent: FieldValue.arrayRemove(toUid)});
          tx.update(toRef, {friendRequests: FieldValue.arrayRemove(fromUid)});
          return;
        }

        const fr = frSnap.data() || {};
        if (fr.fromUid !== fromUid || fr.toUid !== toUid) {
          throw new HttpsError("permission-denied", "Not allowed.");
        }
        if (fr.status !== "pending" || fr.active !== true) {
          tx.update(fromRef, {friendRequestsSent: FieldValue.arrayRemove(toUid)});
          tx.update(toRef, {friendRequests: FieldValue.arrayRemove(fromUid)});
          return;
        }

        const notifId = fr.notifId || friendRequestNotifId(fromUid, toUid);
        const notifRef = db.collection("notifications").doc(String(notifId));

        tx.update(frRef, {status: "denied", active: false, updatedAt: now});
        tx.update(fromRef, {friendRequestsSent: FieldValue.arrayRemove(toUid)});
        tx.update(toRef, {friendRequests: FieldValue.arrayRemove(fromUid)});
        tx.delete(notifRef);
      });

      await logSecurityEvent("friend_request_denied", toUid, {
        fromUid,
        success: true,
      });

      return {ok: true};
    } catch (error: any) {
      await logSecurityEvent("deny_friend_request_failed", toUid, {
        fromUid: req.data?.fromUid,
        error: error.message || "Unknown error",
      });
      throw error;
    }
  }
);

// =====================================================
// 4) acceptFriendRequest - セキュリティ強化版
// =====================================================
export const acceptFriendRequest = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [maxFriendRequestsPerMinute],
  },
  async (req) => {
    const toUid = requireAuth(req);

    try {
      await checkRateLimit(toUid, "acceptFriendRequest");

      const fromUid = asTrimmedString(req.data?.fromUid, "fromUid");

      if (fromUid === toUid) {
        throw new HttpsError("failed-precondition", "Invalid fromUid.");
      }

      if (await isBlockedEitherDirection(fromUid, toUid)) {
        throw new HttpsError("failed-precondition", "Cannot interact with this user.");
      }

      const now = Timestamp.now();
      const reqId = requestDocId(fromUid, toUid);
      const frRef = db.collection("friendRequests").doc(reqId);
      const fromRef = db.collection("users").doc(fromUid);
      const toRef = db.collection("users").doc(toUid);

      const toUserDoc = await db.collection("users").doc(toUid).get();
      const toUserData = toUserDoc.data();
      const toUserNickname = toUserData?.nickname || "名無し";

      await db.runTransaction(async (tx) => {
        await assertNoAccountDeletionMutationInProgress(tx, fromUid, toUid);

        if (await isBlockedEitherDirectionTx(tx, fromUid, toUid)) {
          throw new HttpsError("failed-precondition", "Cannot interact with this user.");
        }

        const [frSnap, fromSnap, toSnap] = await Promise.all([
          tx.get(frRef),
          tx.get(fromRef),
          tx.get(toRef),
        ]);

        if (!fromSnap.exists) throw new HttpsError("not-found", "Sender user missing.");
        if (!toSnap.exists) throw new HttpsError("not-found", "Receiver user missing.");

        const fromData = fromSnap.data() || {};
        const toData = toSnap.data() || {};

        const fromFriendCount = await getFriendCount(tx, fromUid);
        const toFriendCount = await getFriendCount(tx, toUid);

        if (fromFriendCount >= 60) {
          throw new HttpsError("failed-precondition", "申請者のフレンド数が上限に達しています");
        }

        if (toFriendCount >= 60) {
          throw new HttpsError("failed-precondition", "あなたのフレンド数が上限に達しています");
        }

        if (isArrayContains(fromData.friends, toUid) && isArrayContains(toData.friends, fromUid)) {
          tx.update(fromRef, {friendRequestsSent: FieldValue.arrayRemove(toUid)});
          tx.update(toRef, {friendRequests: FieldValue.arrayRemove(fromUid)});
          if (frSnap.exists) tx.update(frRef, {status: "accepted", active: false, updatedAt: now});
          return;
        }

        if (!frSnap.exists) {
          throw new HttpsError("not-found", "Friend request not found.");
        }

        const fr = frSnap.data() || {};
        if (fr.fromUid !== fromUid || fr.toUid !== toUid) {
          throw new HttpsError("permission-denied", "Not allowed.");
        }
        if (fr.status !== "pending" || fr.active !== true) {
          throw new HttpsError("failed-precondition", "Request is not pending.");
        }

        const notifId = fr.notifId || friendRequestNotifId(fromUid, toUid);
        const notifRef = db.collection("notifications").doc(String(notifId));

        tx.update(fromRef, {
          friends: FieldValue.arrayUnion(toUid),
          friendRequestsSent: FieldValue.arrayRemove(toUid),
        });
        tx.update(toRef, {
          friends: FieldValue.arrayUnion(fromUid),
          friendRequests: FieldValue.arrayRemove(fromUid),
        });

        incrementFriendCount(tx, fromUid);
        incrementFriendCount(tx, toUid);

        tx.update(frRef, {status: "accepted", active: false, updatedAt: now});
        tx.delete(notifRef);

        const minUid = fromUid < toUid ? fromUid : toUid;
        const maxUid = fromUid < toUid ? toUid : fromUid;
        const pairId = `${minUid}_${maxUid}`;
        const friendshipRef = db.collection("friendships").doc(pairId);

        const acceptedNotifId = `friend_accepted_${toUid}_${fromUid}_${now.toMillis()}`;

        tx.set(friendshipRef, {
          pairId,
          aUid: minUid,
          bUid: maxUid,
          uids: [minUid, maxUid],
          active: true,
          createdAt: now,
          createdBy: toUid,
          acceptedNotificationId: acceptedNotifId,
        });

        const newFriendCount = fromFriendCount + 1;

        let iconToUnlock: string | null = null;
        if (newFriendCount === 1) iconToUnlock = "icon3";
        else if (newFriendCount === 20) iconToUnlock = "icon6";
        else if (newFriendCount === 40) iconToUnlock = "icon7";
        else if (newFriendCount === 60) iconToUnlock = "icon8";

        if (iconToUnlock) {
          const unlockNotifId = `icon_unlock_${fromUid}_${iconToUnlock}_${now.toMillis()}`;
          const unlockRef = db.collection("notifications").doc(unlockNotifId);
          tx.set(unlockRef, {
            toUid: fromUid,
            fromUid: "system",
            type: "icon_unlocked",
            iconName: iconToUnlock,
            active: true,
            read: false,
            createdAt: now,
            updatedAt: now,
          });
        }

        const acceptedNotifRef = db.collection("notifications").doc(acceptedNotifId);
        tx.set(acceptedNotifRef, {
          type: "friend_accepted",
          toUid: fromUid,
          fromUid: toUid,
          message: `${toUserNickname}さんがフレンド申請を承認しました`,
          active: true,
          read: false,
          notifId: acceptedNotifId,
          createdAt: now,
          updatedAt: now,
        });
      });

      await logSecurityEvent("friend_request_accepted", toUid, {
        fromUid,
        success: true,
      });

      return {ok: true};
    } catch (error: any) {
      await logSecurityEvent("accept_friend_request_failed", toUid, {
        fromUid: req.data?.fromUid,
        error: error.message || "Unknown error",
      });
      throw error;
    }
  }
);

// =====================================================
// 5) reopenFriendRequest - セキュリティ強化版
// =====================================================
export const reopenFriendRequest = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [maxFriendRequestsPerMinute],
  },
  async (req) => {
    const fromUid = requireAuth(req);

    try {
      await checkRateLimit(fromUid, "reopenFriendRequest");

      const toUid = asTrimmedString(req.data?.toUid, "toUid");

      if (toUid === fromUid) {
        throw new HttpsError("failed-precondition", "Invalid toUid.");
      }

      await ensureUserExists(toUid);

      if (await isBlockedEitherDirection(fromUid, toUid)) {
        throw new HttpsError("failed-precondition", "Cannot interact with this user.");
      }

      const now = Timestamp.now();
      const reqId = requestDocId(fromUid, toUid);
      const notifId = friendRequestNotifId(fromUid, toUid);

      const fromRef = db.collection("users").doc(fromUid);
      const toRef = db.collection("users").doc(toUid);
      const frRef = db.collection("friendRequests").doc(reqId);
      const notifRef = db.collection("notifications").doc(notifId);

      await db.runTransaction(async (tx) => {
        await assertNoAccountDeletionMutationInProgress(tx, fromUid, toUid);

        if (await isBlockedEitherDirectionTx(tx, fromUid, toUid)) {
          throw new HttpsError("failed-precondition", "Cannot interact with this user.");
        }

        const [fromSnap, toSnap, frSnap] = await Promise.all([
          tx.get(fromRef),
          tx.get(toRef),
          tx.get(frRef),
        ]);

        if (!fromSnap.exists) throw new HttpsError("not-found", "Sender user missing.");
        if (!toSnap.exists) throw new HttpsError("not-found", "Receiver user missing.");

        const fromData = fromSnap.data() || {};
        const toData = toSnap.data() || {};

        if (isArrayContains(fromData.friends, toUid) || isArrayContains(toData.friends, fromUid)) {
          throw new HttpsError("failed-precondition", "Already friends.");
        }

        if (frSnap.exists) {
          const d = frSnap.data() || {};
          if (d.status === "pending" && d.active === true) {
            throw new HttpsError("already-exists", "Friend request already pending.");
          }
        }

        tx.update(fromRef, {friendRequestsSent: FieldValue.arrayUnion(toUid)});
        tx.update(toRef, {friendRequests: FieldValue.arrayUnion(fromUid)});

        tx.set(frRef, {
          fromUid,
          toUid,
          status: "pending",
          active: true,
          notifId,
          createdAt: frSnap.exists ? frSnap.data()?.createdAt ?? now : now,
          updatedAt: now,
        }, {merge: true});

        tx.set(notifRef, {
          toUid,
          fromUid,
          type: "friend_request",
          requestId: reqId,
          active: true,
          read: false,
          createdAt: now,
          updatedAt: now,
        }, {merge: true});
      });

      await logSecurityEvent("friend_request_reopened", fromUid, {
        toUid,
        success: true,
      });

      return {ok: true, requestId: reqId, notifId};
    } catch (error: any) {
      await logSecurityEvent("reopen_friend_request_failed", fromUid, {
        toUid: req.data?.toUid,
        error: error.message || "Unknown error",
      });
      throw error;
    }
  }
);

// =====================================================
// 6) markNotificationRead - セキュリティ強化版
// =====================================================
export const markNotificationRead = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [maxGeneralOpsPerMinute],
  },
  async (req) => {
    const uid = requireAuth(req);

    try {
      await checkRateLimit(uid, "markNotificationRead");

      const notifId = asTrimmedString(req.data?.notifId, "notifId");
      const deactivate = Boolean(req.data?.deactivate ?? false);

      const ref = db.collection("notifications").doc(notifId);
      const snap = await ref.get();

      if (!snap.exists) {
        throw new HttpsError("not-found", "Notification not found.");
      }

      const n = snap.data() || {};
      if (n.toUid !== uid) {
        throw new HttpsError("permission-denied", "Not allowed.");
      }

      const now = Timestamp.now();
      const update: any = {read: true, updatedAt: now};
      if (deactivate) update.active = false;

      await ref.set(update, {merge: true});

      await logSecurityEvent("notification_read", uid, {
        notifId,
        deactivate,
        success: true,
      });

      return {ok: true};
    } catch (error: any) {
      await logSecurityEvent("mark_notification_read_failed", uid, {
        notifId: req.data?.notifId,
        error: error.message || "Unknown error",
      });
      throw error;
    }
  }
);

// =====================================================
// 7) cleanupFriendRequests
// =====================================================
export const cleanupFriendRequests = onSchedule(
  {region: "us-central1", schedule: "every day 03:15"},
  async () => {
    const now = Timestamp.now();
    const THIRTY_DAYS_MS = 30 * 24 * 60 * 60 * 1000;
    const cutoff = Timestamp.fromMillis(now.toMillis() - THIRTY_DAYS_MS);

    let processedCount = 0;
    let lastDoc: FirebaseFirestore.QueryDocumentSnapshot | null = null;
    const BATCH_SIZE = 500;
    const MAX_ITERATIONS = 10;

    for (let i = 0; i < MAX_ITERATIONS; i++) {
      let query = db.collection("friendRequests")
        .where("status", "==", "pending")
        .where("createdAt", "<=", cutoff)
        .limit(BATCH_SIZE);

      if (lastDoc) {
        query = query.startAfter(lastDoc);
      }

      const snapshot = await query.get();

      if (snapshot.empty) {
        console.log(`Cleanup完了: 合計${processedCount}件処理`);
        break;
      }

      const batches: FirebaseFirestore.WriteBatch[] = [];
      let currentBatch = db.batch();
      let operationCount = 0;
      const MAX_BATCH_OPERATIONS = 450;

      for (const doc of snapshot.docs) {
        const fr = doc.data() || {};
        const fromUid = fr.fromUid;
        const toUid = fr.toUid;
        const notifId = fr.notifId;

        if (typeof fromUid === "string" && typeof toUid === "string") {
          if (operationCount + 4 > MAX_BATCH_OPERATIONS) {
            batches.push(currentBatch);
            currentBatch = db.batch();
            operationCount = 0;
          }

          currentBatch.update(db.collection("users").doc(fromUid), {
            friendRequestsSent: FieldValue.arrayRemove(toUid),
          });
          currentBatch.update(db.collection("users").doc(toUid), {
            friendRequests: FieldValue.arrayRemove(fromUid),
          });
          currentBatch.update(doc.ref, {
            status: "expired",
            active: false,
            updatedAt: now,
          });
          operationCount += 3;

          if (notifId) {
            currentBatch.delete(db.collection("notifications").doc(String(notifId)));
            operationCount += 1;
          }
        }
      }

      if (operationCount > 0) {
        batches.push(currentBatch);
      }

      for (const batch of batches) {
        await batch.commit();
      }

      processedCount += snapshot.docs.length;
      lastDoc = snapshot.docs[snapshot.docs.length - 1];

      console.log(`Batch ${i + 1} 完了: ${snapshot.docs.length}件処理（累計${processedCount}件）`);
    }
  }
);

// =====================================================
// 8) removeFriend - セキュリティ強化版
// =====================================================
export const removeFriend = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [maxFriendRemovalsPerMinute],
  },
  async (req) => {
    const uid = requireAuth(req);

    try {
      await checkRateLimit(uid, "removeFriend");

      const otherUid = asTrimmedString(req.data?.otherUid, "otherUid");

      if (otherUid === uid) {
        throw new HttpsError("failed-precondition", "Invalid otherUid.");
      }

      await ensureUserExists(otherUid);

      const meRef = db.collection("users").doc(uid);
      const otherRef = db.collection("users").doc(otherUid);
      const now = Timestamp.now();

      const minUid = uid < otherUid ? uid : otherUid;
      const maxUid = uid < otherUid ? otherUid : uid;
      const pairId = `${minUid}_${maxUid}`;
      const friendshipRef = db.collection("friendships").doc(pairId);

      let notificationIdToDelete: string | null = null;

      await db.runTransaction(async (tx) => {
        await assertNoAccountDeletionMutationInProgress(tx, uid, otherUid);

        const [meSnap, otherSnap, friendshipSnap] = await Promise.all([
          tx.get(meRef),
          tx.get(otherRef),
          tx.get(friendshipRef),
        ]);

        if (!meSnap.exists) throw new HttpsError("not-found", "User missing.");
        if (!otherSnap.exists) throw new HttpsError("not-found", "Friend missing.");

        const meHadFriend = isArrayContains(meSnap.data()?.friends, otherUid);
        const otherHadFriend = isArrayContains(otherSnap.data()?.friends, uid);

        tx.update(meRef, {friends: FieldValue.arrayRemove(otherUid), updatedAt: now});
        tx.update(otherRef, {friends: FieldValue.arrayRemove(uid), updatedAt: now});

        if (meHadFriend) {
          decrementFriendCount(tx, uid);
        }
        if (otherHadFriend) {
          decrementFriendCount(tx, otherUid);
        }

        if (friendshipSnap.exists) {
          const friendshipData = friendshipSnap.data();

          if (friendshipData?.acceptedNotificationId) {
            notificationIdToDelete = friendshipData.acceptedNotificationId;
          }

          tx.update(friendshipRef, {active: false, updatedAt: now});
        }
      });

      if (notificationIdToDelete) {
        try {
          const notifRef = db.collection("notifications").doc(notificationIdToDelete);
          await notifRef.update({active: false, updatedAt: now});
          console.log(`通知削除成功: ${notificationIdToDelete}`);
        } catch (e) {
          console.error("通知の無効化エラー:", e);
        }
      } else {
        console.log("通知IDが見つからないため、フォールバッククエリを実行");
        try {
          const notificationsRef = db.collection("notifications");

          const [q1, q2] = await Promise.all([
            notificationsRef
              .where("type", "==", "friend_accepted")
              .where("toUid", "==", otherUid)
              .where("fromUid", "==", uid)
              .where("active", "==", true)
              .limit(1)
              .get(),
            notificationsRef
              .where("type", "==", "friend_accepted")
              .where("toUid", "==", uid)
              .where("fromUid", "==", otherUid)
              .where("active", "==", true)
              .limit(1)
              .get(),
          ]);

          if (!q1.empty || !q2.empty) {
            const batch = db.batch();

            for (const doc of q1.docs) {
              batch.update(doc.ref, {active: false, updatedAt: now});
            }

            for (const doc of q2.docs) {
              batch.update(doc.ref, {active: false, updatedAt: now});
            }

            await batch.commit();
            console.log("フォールバッククエリで通知削除成功");
          }
        } catch (e) {
          console.error("フォールバッククエリエラー:", e);
        }
      }

      await logSecurityEvent("friend_removed", uid, {
        otherUid,
        success: true,
      });

      return {ok: true};
    } catch (error: any) {
      await logSecurityEvent("remove_friend_failed", uid, {
        otherUid: req.data?.otherUid,
        error: error.message || "Unknown error",
      });
      throw error;
    }
  }
);

export const blockUser = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
    secrets: [maxGeneralOpsPerMinute],
  },
  async (req) => {
    const uid = requireAuth(req);

    try {
      await checkRateLimit(uid, "blockUser");

      const targetUid = asTrimmedString(req.data?.targetUid, "targetUid");

      if (targetUid === uid) {
        throw new HttpsError("failed-precondition", "Cannot block yourself.");
      }

      await ensureUserExists(targetUid);

      const now = Timestamp.now();
      const blockRef = db.collection("userBlocks").doc(`${uid}_${targetUid}`);
      let acceptedNotificationIdToDeactivate: string | null = null;

      await db.runTransaction(async (tx) => {
        await assertNoAccountDeletionMutationInProgress(tx, uid, targetUid);

        const blockSnap = await tx.get(blockRef);

        acceptedNotificationIdToDeactivate = await cleanupRelationshipForBlock(
          tx,
          uid,
          targetUid,
          now
        );

        tx.set(blockRef, {
          blockerUid: uid,
          blockedUid: targetUid,
          active: true,
          createdAt: blockSnap.exists ? blockSnap.data()?.createdAt ?? now : now,
          updatedAt: now,
        }, {merge: true});
      });

      if (acceptedNotificationIdToDeactivate) {
        try {
          const notifRef = db.collection("notifications").doc(acceptedNotificationIdToDeactivate);
          await notifRef.update({active: false, updatedAt: now});
        } catch (e) {
          console.error("通知の無効化エラー:", e);
        }
      } else {
        try {
          const notificationsRef = db.collection("notifications");

          const [q1, q2] = await Promise.all([
            notificationsRef
              .where("type", "==", "friend_accepted")
              .where("toUid", "==", targetUid)
              .where("fromUid", "==", uid)
              .where("active", "==", true)
              .limit(1)
              .get(),
            notificationsRef
              .where("type", "==", "friend_accepted")
              .where("toUid", "==", uid)
              .where("fromUid", "==", targetUid)
              .where("active", "==", true)
              .limit(1)
              .get(),
          ]);

          if (!q1.empty || !q2.empty) {
            const batch = db.batch();

            for (const doc of q1.docs) {
              batch.update(doc.ref, {active: false, updatedAt: now});
            }

            for (const doc of q2.docs) {
              batch.update(doc.ref, {active: false, updatedAt: now});
            }

            await batch.commit();
          }
        } catch (e) {
          console.error("フォールバッククエリエラー:", e);
        }
      }

      await logSecurityEvent("user_blocked", uid, {
        targetUid,
        success: true,
      });

      return {ok: true};
    } catch (error: any) {
      await logSecurityEvent("block_user_failed", uid, {
        targetUid: req.data?.targetUid,
        error: error.message || "Unknown error",
      });
      throw error;
    }
  }
);

// =====================================================
// 9) syncFriendCounts
// =====================================================
export const syncFriendCounts = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
  },
  async (_req) => {
    const usersSnapshot = await db.collection("users").limit(1000).get();
    const batch = db.batch();
    let count = 0;

    for (const userDoc of usersSnapshot.docs) {
      const userData = userDoc.data();
      const friends = userData.friends || [];
      const friendCount = friends.length;

      const countRef = db.collection("friendCounts").doc(userDoc.id);
      batch.set(countRef, {
        count: friendCount,
        updatedAt: Timestamp.now(),
      });

      count++;

      if (count % 500 === 0) {
        await batch.commit();
      }
    }

    if (count % 500 !== 0) {
      await batch.commit();
    }

    return {ok: true, synced: count};
  });

export const securityAudit = onSchedule(
  {region: "us-central1", schedule: "every day 02:00"},
  async () => {
    const yesterday = Timestamp.fromMillis(Date.now() - 24 * 60 * 60 * 1000);

    const suspiciousLogs = await db.collection("securityLogs")
      .where("timestamp", ">=", yesterday)
      .where("eventType", "==", "friend_request_failed")
      .get();

    if (suspiciousLogs.size > 100) {
      console.error(`⚠️ 異常な失敗リクエスト: ${suspiciousLogs.size}件`);
      // 管理者に通知
    }
  }
);

// =====================================================
// 10) migrateFriendshipNotifications
// =====================================================
export const migrateFriendshipNotifications = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
  }, async (_req) => {
    console.log("friendships移行開始");

    const friendshipsSnapshot = await db.collection("friendships")
      .where("active", "==", true)
      .limit(500)
      .get();

    let migratedCount = 0;
    let errorCount = 0;

    for (const friendshipDoc of friendshipsSnapshot.docs) {
      try {
        const friendshipData = friendshipDoc.data();

        if (friendshipData.acceptedNotificationId) {
          continue;
        }

        const aUid = friendshipData.aUid;
        const bUid = friendshipData.bUid;
        const createdBy = friendshipData.createdBy;

        if (!aUid || !bUid || !createdBy) {
          console.error(`不正なfriendshipデータ: ${friendshipDoc.id}`);
          errorCount++;
          continue;
        }

        const fromUid = createdBy === aUid ? bUid : aUid;
        const toUid = createdBy;

        const notifQuery = await db.collection("notifications")
          .where("type", "==", "friend_accepted")
          .where("toUid", "==", fromUid)
          .where("fromUid", "==", toUid)
          .where("active", "==", true)
          .limit(1)
          .get();

        if (!notifQuery.empty) {
          const notifDoc = notifQuery.docs[0];
          const notifId = notifDoc.id;

          await friendshipDoc.ref.update({
            acceptedNotificationId: notifId,
            updatedAt: Timestamp.now(),
          });

          migratedCount++;
          console.log(`移行成功: ${friendshipDoc.id} -> ${notifId}`);
        } else {
          console.warn(`通知が見つかりません: ${friendshipDoc.id}`);
          errorCount++;
        }
      } catch (e) {
        console.error(`移行エラー (${friendshipDoc.id}):`, e);
        errorCount++;
      }
    }

    console.log(`移行完了: 成功=${migratedCount}, エラー=${errorCount}`);

    return {
      ok: true,
      migrated: migratedCount,
      errors: errorCount,
      total: friendshipsSnapshot.size,
    };
  });

export const verifyDataIntegrity = onCall(
  {
    region: "us-central1",
    enforceAppCheck: true,
  },
  async (req) => {
    requireAuth(req); // 管理者のみ実行可能にする追加チェックも推奨

    const issues: any[] = [];

    // 1. フレンド関係の双方向性チェック
    const usersSnapshot = await db.collection("users").limit(500).get();

    for (const userDoc of usersSnapshot.docs) {
      const userData = userDoc.data();
      const uid = userDoc.id;
      const friends = userData.friends || [];

      for (const friendUid of friends) {
        const friendDoc = await db.collection("users").doc(friendUid).get();

        if (!friendDoc.exists) {
          issues.push({
            type: "missing_friend_user",
            uid,
            friendUid,
          });
          continue;
        }

        const friendData = friendDoc.data() || {};
        const friendFriends = friendData.friends || [];

        if (!friendFriends.includes(uid)) {
          issues.push({
            type: "asymmetric_friendship",
            uid,
            friendUid,
          });
        }
      }
    }

    // 2. フレンドカウントの整合性チェック
    for (const userDoc of usersSnapshot.docs) {
      const uid = userDoc.id;
      const userData = userDoc.data();
      const actualCount = (userData.friends || []).length;

      const countDoc = await db.collection("friendCounts").doc(uid).get();
      const storedCount = countDoc.exists ? (countDoc.data()?.count || 0) : 0;

      if (actualCount !== storedCount) {
        issues.push({
          type: "count_mismatch",
          uid,
          actualCount,
          storedCount,
        });
      }
    }

    return {
      ok: true,
      issuesFound: issues.length,
      issues,
    };
  }
);

export const dailySecurityCheck = onSchedule(
  {region: "us-central1", schedule: "every day 01:00"},
  async () => {
    const report = await SecurityAuditor.generateSecurityReport(24);

    console.log("📊 日次セキュリティレポート", report);

    // 異常値があれば管理者に通知
    if (report.failedRequestsCount > 100) {
      console.error("⚠️ 失敗リクエストが異常に多い");
      // メール通知などを実装
    }

    if (report.suspiciousUsersCount > 10) {
      console.error("⚠️ 疑わしいユーザーが多数検出");
    }
  }
);
