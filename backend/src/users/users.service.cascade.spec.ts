import * as bcrypt from 'bcrypt';
import { UsersService } from './users.service';
import { UnauthorizedException } from '@nestjs/common';

jest.mock('bcrypt', () => ({
  compare: jest.fn(),
  hash: jest.fn(),
}));

describe('UsersService.deleteAccount – cascade', () => {
  let service: UsersService;

  const mockUser = {
    id: 7,
    password: '$2b$10$validhashhere........................................',
    username: 'u',
    tag: '1234',
  };

  const mockRepo = {
    findOne: jest.fn(),
    remove: jest.fn().mockResolvedValue(undefined),
  };
  const mockRefreshTokens = {
    revokeAllForUser: jest.fn().mockResolvedValue(undefined),
  };

  beforeEach(() => {
    jest.clearAllMocks();
    mockRepo.remove.mockResolvedValue(undefined);

    service = new UsersService(mockRepo as never, mockRefreshTokens as never);
  });

  it('rejects with UnauthorizedException when password is wrong', async () => {
    (bcrypt.compare as jest.Mock).mockResolvedValue(false);
    mockRepo.findOne.mockResolvedValue(mockUser);

    await expect(service.deleteAccount(7, 'wrong')).rejects.toThrow(
      UnauthorizedException,
    );

    // A wrong password must abort before any destructive work fires.
    expect(mockRefreshTokens.revokeAllForUser).not.toHaveBeenCalled();
    expect(mockRepo.remove).not.toHaveBeenCalled();
  });

  it('revokes refresh tokens before a failing removal (no loginable zombie)', async () => {
    (bcrypt.compare as jest.Mock).mockResolvedValue(true);
    mockRepo.findOne.mockResolvedValue(mockUser);
    mockRepo.remove.mockRejectedValueOnce(new Error('delete aborted'));

    await expect(service.deleteAccount(7, 'correct-password')).rejects.toThrow(
      'delete aborted',
    );

    // Session is killed up front, so a stolen refresh token cannot be exchanged
    // for a fresh access JWT: the "deleted" account is not loginable.
    expect(mockRefreshTokens.revokeAllForUser).toHaveBeenCalledWith(7);
    expect(
      mockRefreshTokens.revokeAllForUser.mock.invocationCallOrder[0],
    ).toBeLessThan(mockRepo.remove.mock.invocationCallOrder[0]);
  });

  it('tells the realtime layer after the row is removed, never on a failed removal', async () => {
    (bcrypt.compare as jest.Mock).mockResolvedValue(true);
    mockRepo.findOne.mockResolvedValue(mockUser);
    const deleted: number[] = [];
    service.onAccountDeleted((id) => deleted.push(id));

    mockRepo.remove.mockRejectedValueOnce(new Error('delete aborted'));
    await expect(
      service.deleteAccount(7, 'correct-password'),
    ).rejects.toThrow();
    expect(deleted).toEqual([]);

    await service.deleteAccount(7, 'correct-password');
    expect(deleted).toEqual([7]);
  });

  it('a failing listener does not fail the delete', async () => {
    (bcrypt.compare as jest.Mock).mockResolvedValue(true);
    mockRepo.findOne.mockResolvedValue(mockUser);
    service.onAccountDeleted(() => {
      throw new Error('listener');
    });

    await expect(
      service.deleteAccount(7, 'correct-password'),
    ).resolves.toBeUndefined();
  });
});
