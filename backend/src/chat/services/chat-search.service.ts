import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Server, Socket } from 'socket.io';
import { UsersService } from '../../users/users.service';
import { DevicesService } from '../../key-bundles/devices.service';
import { DeviceListService } from '../../key-bundles/device-list.service';
import {
  DEFAULT_DEVICE_ID,
  PreKeyBundleResponse,
} from '../../key-bundles/key-bundles.service';
import { validateDto } from '../utils/dto.validator';
import { socketData } from '../utils/socket-data';
import { SearchUsersDto, SetRequestQueueDto } from '../dto/chat.dto';
import { deviceAuthorizationPayload } from '../mappers/device-authorization.mapper';
import { ChatKeyExchangeService } from './chat-key-exchange.service';

/**
 * Plan B5: how many one-time pre-keys searches may spend per TARGET device per
 * window, whoever searches. Past it the answer carries the signed pre-key
 * alone (X3DH without the OTP, what an exhausted pool already serves), so a
 * handle search can no longer drain a pool. Per process, like the gateway
 * throttles; bounded by the device map cap.
 */
export const SEARCH_OTP_BUDGET = 5;
export const SEARCH_OTP_WINDOW_MS = 60 * 60 * 1000;
const SEARCH_OTP_MAP_MAX_ENTRIES = 10000;

/**
 * First contact (metadata-privacy PR3.2, design §4.4).
 *
 * While `BOX_ENABLED=true`, `searchUsers` answers any other account's handle,
 * stranger or friend alike, with everything a first contact needs in ONE
 * identity call: per addressable device a bundle (its next one-time pre-key
 * spent, at most [SEARCH_OTP_BUDGET] per device per window — past it the
 * bundle carries no one-time pre-key, plan B5), the request queue that device published, and the account's
 * DAK-signed list so the searcher verifies the device set instead of taking
 * the server's word. With the box off it answers with no device and no list,
 * and claims nothing. Residual
 * (design §5): identity sees "A looked up B", once — the search is not logged.
 *
 * `setRequestQueue` is how a device publishes that queue.
 */
@Injectable()
export class ChatSearchService {
  private readonly logger = new Logger(ChatSearchService.name);
  /** `userId:deviceId` → times a search spent one of its OTPs, in window. */
  private readonly searchOtpSpends = new Map<string, number[]>();
  /**
   * Each socket's last search. The answer carries no correlation id and the
   * client pairs answers with its searches by order (`FriendsProvider`
   * drops every search queued ahead of the one an answer names), so a
   * socket's searches are answered one after another, in arrival order: a
   * quick lookup overtaking a slow one cost a restored device with 27
   * friends 25 of 27 answers, and the retries its whole throttle allowance
   * (2026-12-07).
   */
  private readonly searchTail = new WeakMap<Socket, Promise<void>>();

  constructor(
    private readonly usersService: UsersService,
    private readonly devicesService: DevicesService,
    private readonly deviceListService: DeviceListService,
    private readonly chatKeyExchangeService: ChatKeyExchangeService,
    private readonly configService: ConfigService,
  ) {}

  async handleSearchUsers(
    client: Socket,
    data: unknown,
    server: Server,
  ): Promise<void> {
    const currentUserId = socketData(client).user?.id;
    if (!currentUserId) return;
    // [answerSearch] never throws, so one failed search cannot break the chain.
    const answered = (this.searchTail.get(client) ?? Promise.resolve()).then(
      () => this.answerSearch(client, currentUserId, data, server),
    );
    this.searchTail.set(client, answered);
    return answered;
  }

  private async answerSearch(
    client: Socket,
    currentUserId: number,
    data: unknown,
    server: Server,
  ): Promise<void> {
    try {
      const dto = validateDto(SearchUsersDto, data);
      const [username, tag] = dto.handle.split('#');
      const user = await this.usersService.findByUsernameAndTag(username, tag);
      // Self answers empty BEFORE anything is claimed: a search must never
      // spend a pre-key it is not going to hand out. With the box on, a friend
      // is answered like anyone (owner decision 4): a friendship made over the
      // box has no server row, so the server cannot tell, and must not appear
      // to. Since Phase 4 step 5 NO friendship has a server row, so the box-off
      // branch no longer tells friends from strangers either: a stranger is
      // answered, but with no device and no list: only a box first contact
      // uses them, so a claim would spend a pre-key for nothing (G5 review).
      // UNSET is off, as `app.module.ts` registers BoxModule.
      if (!user || user.id === currentUserId) {
        client.emit('searchUsersResult', []);
        return;
      }
      const boxOn = this.configService.get<string>('BOX_ENABLED') === 'true';
      client.emit('searchUsersResult', [
        {
          // Decision 138: no photo field. A profile photo reaches a friend
          // over the box; the server shows none to a searcher.
          id: user.id,
          username: user.username,
          tag: user.tag,
          about: user.about ?? null,
          ...(boxOn
            ? await this.reach(user.id, server)
            : { devices: [], authorization: null }),
        },
      ]);
    } catch (error) {
      client.emit('error', {
        message: error instanceof Error ? error.message : 'Search failed',
      });
    }
  }

  /**
   * The devices and signed list of [userId] a first contact may address.
   *
   * An account that owes a replacement enrollment gets NEITHER, the same
   * refusal `getDeviceList` makes (amendment (xlv) clause 2): its roster
   * cannot receive, so a first contact sent to it would be lost in silence —
   * and nothing is claimed for it.
   */
  private async reach(userId: number, server: Server) {
    if (
      (await this.deviceListService.pendingReplacementVersion(userId)) !== null
    ) {
      return { devices: [], authorization: null };
    }
    const devices: Array<{
      deviceId: number;
      bundle: PreKeyBundleResponse;
      requestSid: string | null;
      sealPub: string | null;
    }> = [];
    for (const address of await this.devicesService.firstContactDevices(
      userId,
    )) {
      const slot = this.takeSearchOtp(userId, address.deviceId);
      let bundle: PreKeyBundleResponse | null = null;
      try {
        bundle = await this.chatKeyExchangeService.claimBundle(
          userId,
          address.deviceId,
          server,
          slot !== null,
        );
      } finally {
        // A slot that spent nothing (device gone, empty pool, a throw) is
        // given back, so an empty pool does not burn the hour's budget.
        if (slot !== null && bundle?.oneTimePreKeyId == null) {
          this.refundSearchOtp(userId, address.deviceId, slot);
        }
      }
      // Gone between the listing and the claim (a revoke or reset racing the
      // search): a device with no bundle cannot be reached, so it is not served.
      if (!bundle) continue;
      devices.push({
        deviceId: address.deviceId,
        bundle,
        requestSid: address.requestSid,
        sealPub: address.requestSealPub,
      });
    }
    return {
      devices,
      authorization: deviceAuthorizationPayload(
        await this.deviceListService.getAuthorization(userId),
      ),
    };
  }

  /**
   * Takes one slot of [userId]'s device [deviceId] OTP budget: returns the
   * slot's timestamp while fewer than [SEARCH_OTP_BUDGET] searches spent one in
   * the last [SEARCH_OTP_WINDOW_MS], else null. Keyed by target, never by
   * caller, so many callers share one budget (plan B5).
   *
   * Fail-closed: a target with no live entry while the map is full (after
   * sweeping expired entries) gets null. Nothing is ever evicted to make room,
   * so the bound can only withhold OTPs, never hand a drained target a fresh
   * budget.
   */
  private takeSearchOtp(userId: number, deviceId: number): number | null {
    const now = Date.now();
    const key = `${userId}:${deviceId}`; // log-guard: key
    const existing = this.searchOtpSpends.get(key);
    const recent = (existing ?? []).filter(
      (t) => now - t < SEARCH_OTP_WINDOW_MS,
    );
    if (recent.length >= SEARCH_OTP_BUDGET) {
      this.searchOtpSpends.set(key, recent);
      return null;
    }
    if (!existing && this.searchOtpSpends.size >= SEARCH_OTP_MAP_MAX_ENTRIES) {
      for (const [k, times] of this.searchOtpSpends) {
        if (times.every((t) => now - t >= SEARCH_OTP_WINDOW_MS)) {
          this.searchOtpSpends.delete(k);
        }
      }
      if (this.searchOtpSpends.size >= SEARCH_OTP_MAP_MAX_ENTRIES) return null;
    }
    recent.push(now);
    this.searchOtpSpends.set(key, recent);
    return now;
  }

  /** Gives back a slot [takeSearchOtp] handed out that spent no pre-key. */
  private refundSearchOtp(userId: number, deviceId: number, slot: number) {
    const key = `${userId}:${deviceId}`; // log-guard: key
    const times = this.searchOtpSpends.get(key);
    if (!times) return;
    const i = times.indexOf(slot);
    if (i >= 0) times.splice(i, 1);
    if (times.length === 0) this.searchOtpSpends.delete(key);
  }

  /**
   * Publishes the CALLER's request queue on the device its session names —
   * never a device from the payload (the same rule as key uploads, wire.md
   * "Per-device key material"). Answers `requestQueueSet { success, error? }`:
   * `invalid_payload`, `unknown_device` (no live row), `internal`.
   */
  async handleSetRequestQueue(client: Socket, data: unknown): Promise<void> {
    const user = socketData(client).user;
    if (!user) return;

    let dto: SetRequestQueueDto;
    try {
      dto = validateDto(SetRequestQueueDto, data);
    } catch {
      client.emit('requestQueueSet', {
        success: false,
        error: 'invalid_payload',
      });
      return;
    }
    try {
      const stored = await this.devicesService.setRequestQueue(
        user.id,
        user.deviceId ?? DEFAULT_DEVICE_ID,
        dto.sid,
        dto.sealPub,
      );
      client.emit(
        'requestQueueSet',
        stored
          ? { success: true }
          : { success: false, error: 'unknown_device' },
      );
    } catch (error) {
      // Never the sid: it is a capability.
      this.logger.error(
        `setRequestQueue failed: ${error instanceof Error ? error.message : String(error)}`,
      );
      client.emit('requestQueueSet', { success: false, error: 'internal' });
    }
  }

  /**
   * The request queues of the CALLER's OTHER live devices (metadata-privacy
   * PR3.1 sibling queues, owner decision 26): a device swaps its self-queue
   * address with each sibling by sending an E2E `queue_handoff` into that
   * sibling's request queue. Own account only, so it names nobody the server
   * does not already tie to the caller; no pre-key is claimed (siblings
   * already hold sessions). Answers `ownRequestQueues { success, devices }`,
   * `devices` = `[{ deviceId, requestSid, sealPub }]` oldest first, null
   * until that device publishes; refusals `internal`, `rate_limited`.
   */
  async handleGetOwnRequestQueues(client: Socket): Promise<void> {
    const user = socketData(client).user;
    if (!user) return;
    const callerDeviceId = user.deviceId ?? DEFAULT_DEVICE_ID;
    try {
      const addresses = await this.devicesService.firstContactDevices(user.id);
      client.emit('ownRequestQueues', {
        success: true,
        devices: addresses
          .filter((address) => address.deviceId !== callerDeviceId)
          .map((address) => ({
            deviceId: address.deviceId,
            requestSid: address.requestSid,
            sealPub: address.requestSealPub,
          })),
      });
    } catch (error) {
      // Never a sid: each one is a capability.
      this.logger.error(
        `getOwnRequestQueues failed: ${error instanceof Error ? error.message : String(error)}`,
      );
      client.emit('ownRequestQueues', { success: false, error: 'internal' });
    }
  }
}
