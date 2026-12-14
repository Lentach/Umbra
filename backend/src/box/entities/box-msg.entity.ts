import {
  Column,
  Entity,
  Index,
  JoinColumn,
  ManyToOne,
  PrimaryColumn,
} from 'typeorm';
import { BoxQueue } from './box-queue.entity';

/**
 * One undelivered blob. `ack` deletes it (I3); otherwise it expires 30-31
 * days after it was sent. There is no sender column and none may be added
 * (I2): `send` is unsigned and carries no sender key.
 *
 * `createdAt` is midnight UTC of the send day and `expiresAt` midnight UTC 31
 * days on (`box-time.ts`): no finer instant is stored. The order of a queue's
 * messages is `seq`, never a time.
 */
@Entity('box_msgs')
@Index('idx_box_msgs_rid_seq', ['rid', 'seq'])
@Index('idx_box_msgs_expires', ['expiresAt'])
export class BoxMsg {
  @PrimaryColumn({ type: 'bytea', primaryKeyConstraintName: 'pk_box_msgs' })
  id: Buffer;

  @Column({ type: 'bytea' })
  rid: Buffer;

  @ManyToOne(() => BoxQueue, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'rid', foreignKeyConstraintName: 'fk_box_msgs_rid' })
  queue?: BoxQueue;

  /** Exactly 16384 bytes (I5). */
  @Column({ type: 'bytea' })
  blob: Buffer;

  @Column({ type: 'timestamptz' })
  createdAt: Date;

  /**
   * The message's place in its queue: 1 + the highest `seq` the queue held
   * when it was stored. Orders a queue only; restarts when the queue empties.
   */
  @Column({ type: 'int', default: 0 })
  seq: number;

  @Column({ type: 'timestamptz' })
  expiresAt: Date;

  /**
   * Sent with `mode: 'quiet'` (decision 61, migration 0025): delivered like
   * any blob, never wakes a device.
   */
  @Column({ type: 'boolean', default: false })
  quiet: boolean;
}
