// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "./interfaces/IERC20.sol";
import {SafeTransferLib} from "./libraries/SafeTransferLib.sol";

/// @title TokenStreams
/// @notice Linear token streams (vesting / payroll). A sender locks `deposit` tokens that unlock
/// continuously between `start` and `end`. The recipient withdraws what has unlocked; either party
/// can cancel, which pays the recipient the unlocked part and refunds the rest to the sender. If the
/// token refuses the payment to the recipient, that part stays in the stream for them.
/// @dev Fee-on-transfer tokens are rejected at creation (received amount must equal the deposit).
/// Rebasing tokens are unsupported. State is updated before every external call and all
/// state-changing entry points are guarded by a reentrancy lock.
contract TokenStreams {
    using SafeTransferLib for IERC20;

    struct Stream {
        address sender;
        address recipient;
        IERC20 token;
        uint128 deposit;
        uint128 withdrawn;
        uint40 start;
        uint40 end;
    }

    error ZeroAddress();
    error InvalidRecipient();
    error ZeroAmount();
    error InvalidTimes();
    error AmountTooLarge();
    error FeeOnTransferUnsupported();
    error StreamNotFound();
    error NotRecipient();
    error NotParticipant();
    error ExceedsWithdrawable();
    error Reentrancy();

    event StreamCreated(
        uint256 indexed id,
        address indexed sender,
        address indexed recipient,
        address token,
        uint256 deposit,
        uint40 start,
        uint40 end
    );
    event Withdrawn(uint256 indexed id, address indexed recipient, uint256 amount);
    /// @dev `recipientAmount` is what was paid; it is 0 when `PayoutDeferred` was emitted as well.
    event Cancelled(uint256 indexed id, uint256 recipientAmount, uint256 senderRefund);
    /// @dev The token refused to pay the recipient during `cancel`; `amount` stays withdrawable.
    event PayoutDeferred(uint256 indexed id, address indexed recipient, uint256 amount);

    uint256 public nextStreamId = 1;
    mapping(uint256 => Stream) private _streams;
    uint256 private _locked = 1;

    modifier nonReentrant() {
        if (_locked != 1) revert Reentrancy();
        _locked = 2;
        _;
        _locked = 1;
    }

    function getStream(uint256 id) external view returns (Stream memory) {
        return _existing(id);
    }

    /// @notice Tokens unlocked so far (including already withdrawn ones).
    function streamedAmount(uint256 id) public view returns (uint256) {
        Stream storage s = _existing(id);
        return _streamed(s);
    }

    /// @notice Tokens the recipient can withdraw right now.
    function withdrawable(uint256 id) public view returns (uint256) {
        Stream storage s = _existing(id);
        return _streamed(s) - s.withdrawn;
    }

    /// @notice Tokens still owed by the stream: deposit minus what was already withdrawn.
    function remainingBalance(uint256 id) external view returns (uint256) {
        Stream storage s = _existing(id);
        return s.deposit - s.withdrawn;
    }

    /// @notice Locks `deposit` tokens that unlock between `start` and `end`.
    /// @dev `start` must not be earlier than the block that includes the transaction. For a stream
    /// that begins right away use `createWithDuration`: the time of that block is not known yet.
    function create(address recipient, IERC20 token, uint256 deposit, uint40 start, uint40 end)
        external
        nonReentrant
        returns (uint256 id)
    {
        return _create(recipient, token, deposit, start, end);
    }

    /// @notice Like `create`, for a stream that begins in this block and lasts `duration` seconds.
    function createWithDuration(address recipient, IERC20 token, uint256 deposit, uint40 duration)
        external
        nonReentrant
        returns (uint256 id)
    {
        if (duration > type(uint40).max - block.timestamp) revert InvalidTimes();
        uint40 start = uint40(block.timestamp);
        return _create(recipient, token, deposit, start, start + duration);
    }

    function withdraw(uint256 id, uint256 amount) external nonReentrant {
        Stream storage s = _existing(id);
        if (msg.sender != s.recipient) revert NotRecipient();
        if (amount == 0) revert ZeroAmount();
        if (amount > _streamed(s) - s.withdrawn) revert ExceedsWithdrawable();

        IERC20 token = s.token;
        address recipient = s.recipient;
        // Safe: amount <= deposit - withdrawn, which fits in uint128.
        s.withdrawn += uint128(amount);
        bool finished = s.withdrawn == s.deposit;
        if (finished) delete _streams[id];

        token.safeTransfer(recipient, amount);
        emit Withdrawn(id, recipient, amount);
    }

    /// @notice Ends the stream. The recipient receives the unlocked, not yet withdrawn part and
    /// the sender gets the remainder. Callable by the sender or the recipient.
    /// @dev Tokens such as USDC can block an address. A blocked recipient must not be able to hold
    /// the sender's refund, so a failed payment to the recipient does not revert: the stream stays,
    /// settled at exactly the unpaid amount, for `withdraw` or another `cancel`. The same happens if
    /// the caller supplies too little gas for that payment. A failed refund does revert, because the
    /// recipient can still withdraw everything on schedule.
    function cancel(uint256 id) external nonReentrant {
        Stream storage stored = _existing(id);
        Stream memory s = stored;
        if (msg.sender != s.sender && msg.sender != s.recipient) revert NotParticipant();

        uint256 toRecipient = _streamed(s) - s.withdrawn;
        uint256 toSender = s.deposit - s.withdrawn - toRecipient;
        if (toRecipient == 0) {
            delete _streams[id];
        } else {
            // Settle before the external calls: only the recipient's part is left, fully unlocked.
            // Safe: withdrawn + toRecipient <= deposit, which fits in uint128.
            stored.deposit = s.withdrawn + uint128(toRecipient);
            if (block.timestamp < s.end) stored.end = uint40(block.timestamp);

            if (s.token.trySafeTransfer(s.recipient, toRecipient)) {
                delete _streams[id];
            } else {
                emit PayoutDeferred(id, s.recipient, toRecipient);
                toRecipient = 0;
            }
        }

        if (toSender > 0) s.token.safeTransfer(s.sender, toSender);
        emit Cancelled(id, toRecipient, toSender);
    }

    /// @dev Callers hold the reentrancy lock.
    function _create(address recipient, IERC20 token, uint256 deposit, uint40 start, uint40 end)
        private
        returns (uint256 id)
    {
        if (recipient == address(0) || address(token) == address(0)) revert ZeroAddress();
        // Neither can withdraw, so whatever `cancel` pays them would be lost.
        if (recipient == address(this) || recipient == address(token)) revert InvalidRecipient();
        if (deposit == 0) revert ZeroAmount();
        if (deposit > type(uint128).max) revert AmountTooLarge();
        if (start < block.timestamp || end <= start) revert InvalidTimes();

        id = nextStreamId++;
        _streams[id] = Stream({
            sender: msg.sender,
            recipient: recipient,
            token: token,
            deposit: uint128(deposit),
            withdrawn: 0,
            start: start,
            end: end
        });

        uint256 balanceBefore = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), deposit);
        if (token.balanceOf(address(this)) - balanceBefore != deposit) {
            revert FeeOnTransferUnsupported();
        }

        emit StreamCreated(id, msg.sender, recipient, address(token), deposit, start, end);
    }

    function _existing(uint256 id) private view returns (Stream storage s) {
        s = _streams[id];
        if (s.sender == address(0)) revert StreamNotFound();
    }

    function _streamed(Stream memory s) private view returns (uint256) {
        if (block.timestamp <= s.start) return 0;
        if (block.timestamp >= s.end) return s.deposit;
        return (uint256(s.deposit) * (block.timestamp - s.start)) / (s.end - s.start);
    }
}
