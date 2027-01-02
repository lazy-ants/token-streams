// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokenStreams} from "../src/TokenStreams.sol";
import {IERC20} from "../src/interfaces/IERC20.sol";
import {SafeTransferLib} from "../src/libraries/SafeTransferLib.sol";
import {
    MockERC20,
    BlocklistToken,
    CallbackToken,
    FeeOnTransferToken,
    ReentrantToken,
    IStreamsLike
} from "./mocks/MockERC20.sol";

contract TokenStreamsTest is Test {
    TokenStreams streams;
    MockERC20 token;

    address sender = makeAddr("sender");
    address recipient = makeAddr("recipient");
    address stranger = makeAddr("stranger");

    uint256 constant DEPOSIT = 1_000e18;
    uint256 constant DURATION = 1_000;
    uint40 start;
    uint40 end;

    function setUp() public {
        streams = new TokenStreams();
        token = new MockERC20();
        token.mint(sender, 10_000e18);
        vm.prank(sender);
        token.approve(address(streams), type(uint256).max);

        start = uint40(block.timestamp + 100);
        end = start + uint40(DURATION);
    }

    function _create() internal returns (uint256 id) {
        vm.prank(sender);
        id = streams.create(recipient, IERC20(address(token)), DEPOSIT, start, end);
    }

    function test_createLocksFundsAndStoresStream() public {
        uint256 id = _create();
        assertEq(id, 1);
        assertEq(token.balanceOf(address(streams)), DEPOSIT);
        TokenStreams.Stream memory s = streams.getStream(id);
        assertEq(s.sender, sender);
        assertEq(s.recipient, recipient);
        assertEq(s.deposit, DEPOSIT);
    }

    function test_createWithDurationBeginsInTheBlockThatIncludesIt() public {
        // The sender signs now; the transaction is included 12 seconds later.
        uint40 signedAt = uint40(block.timestamp);
        vm.warp(block.timestamp + 12);

        vm.startPrank(sender);
        vm.expectRevert(TokenStreams.InvalidTimes.selector);
        streams.create(
            recipient, IERC20(address(token)), DEPOSIT, signedAt, signedAt + uint40(DURATION)
        );

        uint40 included = uint40(block.timestamp);
        vm.expectEmit(address(streams));
        emit TokenStreams.StreamCreated(
            1, sender, recipient, address(token), DEPOSIT, included, included + uint40(DURATION)
        );
        uint256 id = streams.createWithDuration(
            recipient, IERC20(address(token)), DEPOSIT, uint40(DURATION)
        );
        vm.stopPrank();

        assertEq(token.balanceOf(address(streams)), DEPOSIT);
        assertEq(streams.withdrawable(id), 0);
        vm.warp(included + DURATION / 4);
        assertEq(streams.withdrawable(id), DEPOSIT / 4);
        vm.warp(included + DURATION);
        assertEq(streams.withdrawable(id), DEPOSIT);
    }

    function test_createWithDurationValidation() public {
        IERC20 t = IERC20(address(token));
        vm.startPrank(sender);
        vm.expectRevert(TokenStreams.InvalidTimes.selector);
        streams.createWithDuration(recipient, t, DEPOSIT, 0);
        uint40 longest = type(uint40).max - uint40(block.timestamp);
        vm.expectRevert(TokenStreams.InvalidTimes.selector);
        streams.createWithDuration(recipient, t, DEPOSIT, longest + 1);
        vm.expectRevert(TokenStreams.InvalidTimes.selector);
        streams.createWithDuration(recipient, t, DEPOSIT, type(uint40).max);
        vm.expectRevert(TokenStreams.ZeroAmount.selector);
        streams.createWithDuration(recipient, t, 0, 1);
        vm.expectRevert(TokenStreams.InvalidRecipient.selector);
        streams.createWithDuration(address(streams), t, DEPOSIT, 1);

        uint256 id = streams.createWithDuration(recipient, t, DEPOSIT, longest);
        vm.stopPrank();
        assertEq(streams.getStream(id).end, type(uint40).max);
    }

    function test_bothWaysToCreateShareTheReentrancyLock() public {
        CallbackToken evil = new CallbackToken();
        evil.mint(sender, 2 * DEPOSIT);
        IERC20 t = IERC20(address(evil));
        bytes memory again = abi.encodeCall(streams.createWithDuration, (recipient, t, 1, 1));
        bytes memory locked = abi.encodeWithSelector(TokenStreams.Reentrancy.selector);

        vm.startPrank(sender);
        evil.approve(address(streams), type(uint256).max);
        evil.arm(address(streams), again);
        streams.create(recipient, t, DEPOSIT, start, end);
        assertEq(evil.answer(), locked);

        evil.arm(address(streams), again);
        streams.createWithDuration(recipient, t, DEPOSIT, uint40(DURATION));
        assertEq(evil.answer(), locked);
        vm.stopPrank();
        assertEq(streams.nextStreamId(), 3);
    }

    function test_remainingBalanceTracksWithdrawals() public {
        uint256 id = _create();
        assertEq(streams.remainingBalance(id), DEPOSIT);
        vm.warp(start + DURATION / 2);
        vm.prank(recipient);
        streams.withdraw(id, DEPOSIT / 5);
        assertEq(streams.remainingBalance(id), DEPOSIT - DEPOSIT / 5);
    }

    function test_nothingUnlockedBeforeStart() public {
        uint256 id = _create();
        assertEq(streams.withdrawable(id), 0);
        vm.warp(start);
        assertEq(streams.withdrawable(id), 0);
    }

    function test_linearUnlock() public {
        uint256 id = _create();
        vm.warp(start + DURATION / 4);
        assertEq(streams.streamedAmount(id), DEPOSIT / 4);
        vm.warp(start + DURATION / 2);
        assertEq(streams.streamedAmount(id), DEPOSIT / 2);
        vm.warp(end + 365 days);
        assertEq(streams.streamedAmount(id), DEPOSIT);
    }

    function test_withdrawPartialThenRest() public {
        uint256 id = _create();
        vm.warp(start + DURATION / 2);

        vm.prank(recipient);
        streams.withdraw(id, DEPOSIT / 4);
        assertEq(token.balanceOf(recipient), DEPOSIT / 4);
        assertEq(streams.withdrawable(id), DEPOSIT / 4);

        vm.warp(end);
        vm.prank(recipient);
        streams.withdraw(id, DEPOSIT - DEPOSIT / 4);
        assertEq(token.balanceOf(recipient), DEPOSIT);
        assertEq(token.balanceOf(address(streams)), 0);

        vm.expectRevert(TokenStreams.StreamNotFound.selector); // fully paid streams are deleted
        streams.getStream(id);
    }

    function test_withdrawGuards() public {
        uint256 id = _create();
        vm.warp(start + DURATION / 2);

        vm.prank(stranger);
        vm.expectRevert(TokenStreams.NotRecipient.selector);
        streams.withdraw(id, 1);

        vm.startPrank(recipient);
        vm.expectRevert(TokenStreams.ZeroAmount.selector);
        streams.withdraw(id, 0);
        vm.expectRevert(TokenStreams.ExceedsWithdrawable.selector);
        streams.withdraw(id, DEPOSIT / 2 + 1);
        vm.stopPrank();
    }

    function test_cancelMidStreamSplitsFunds() public {
        uint256 id = _create();
        vm.warp(start + DURATION / 4);

        vm.prank(sender);
        streams.cancel(id);

        assertEq(token.balanceOf(recipient), DEPOSIT / 4);
        assertEq(token.balanceOf(sender), 10_000e18 - DEPOSIT / 4);
        assertEq(token.balanceOf(address(streams)), 0);
        vm.expectRevert(TokenStreams.StreamNotFound.selector);
        streams.cancel(id);
    }

    function test_cancelByRecipientAndAfterPartialWithdraw() public {
        uint256 id = _create();
        vm.warp(start + DURATION / 2);
        vm.prank(recipient);
        streams.withdraw(id, DEPOSIT / 4);

        vm.prank(recipient);
        streams.cancel(id);

        assertEq(token.balanceOf(recipient), DEPOSIT / 2);
        assertEq(token.balanceOf(sender), 10_000e18 - DEPOSIT / 2);
    }

    function test_cancelBeforeStartRefundsEverything() public {
        uint256 id = _create();
        vm.prank(sender);
        streams.cancel(id);
        assertEq(token.balanceOf(sender), 10_000e18);
        assertEq(token.balanceOf(recipient), 0);
    }

    function test_cancelOnlyParticipants() public {
        uint256 id = _create();
        vm.prank(stranger);
        vm.expectRevert(TokenStreams.NotParticipant.selector);
        streams.cancel(id);
    }

    function test_createValidation() public {
        vm.startPrank(sender);
        IERC20 t = IERC20(address(token));
        vm.expectRevert(TokenStreams.ZeroAddress.selector);
        streams.create(address(0), t, DEPOSIT, start, end);
        vm.expectRevert(TokenStreams.ZeroAmount.selector);
        streams.create(recipient, t, 0, start, end);
        vm.expectRevert(TokenStreams.InvalidTimes.selector);
        streams.create(recipient, t, DEPOSIT, uint40(block.timestamp - 1), end);
        vm.expectRevert(TokenStreams.InvalidTimes.selector);
        streams.create(recipient, t, DEPOSIT, start, start);
        vm.expectRevert(TokenStreams.AmountTooLarge.selector);
        streams.create(recipient, t, uint256(type(uint128).max) + 1, start, end);
        vm.stopPrank();
    }

    /// Neither address can call `withdraw`, and `cancel` would hand the unlocked part to a contract
    /// that has no way to give it back.
    function test_recipientThatCouldNeverWithdrawIsRejected() public {
        address[2] memory dead = [address(streams), address(token)];
        for (uint256 i = 0; i < dead.length; i++) {
            vm.prank(sender);
            vm.expectRevert(TokenStreams.InvalidRecipient.selector);
            streams.create(dead[i], IERC20(address(token)), DEPOSIT, start, end);
        }
        assertEq(token.balanceOf(address(streams)), 0);
    }

    /// Every withdrawal is computed from the total, so rounding does not add up.
    function test_roundingDoesNotAccumulateOverWithdrawals() public {
        vm.prank(sender);
        uint256 id = streams.create(recipient, IERC20(address(token)), 100, start, start + 7);
        for (uint256 t = 1; t <= 6; t++) {
            vm.warp(start + t);
            uint256 amount = streams.withdrawable(id);
            vm.prank(recipient);
            streams.withdraw(id, amount);
            assertEq(token.balanceOf(recipient), 100 * t / 7);
        }
        vm.prank(sender);
        streams.cancel(id);
        assertEq(token.balanceOf(recipient), 85); // 600 / 7 = 85.7
    }

    function test_feeOnTransferTokenIsRejected() public {
        FeeOnTransferToken fee = new FeeOnTransferToken();
        fee.mint(sender, DEPOSIT);
        vm.startPrank(sender);
        fee.approve(address(streams), DEPOSIT);
        vm.expectRevert(TokenStreams.FeeOnTransferUnsupported.selector);
        streams.create(recipient, IERC20(address(fee)), DEPOSIT, start, end);
        vm.stopPrank();
    }

    function test_insufficientAllowanceOrBalanceReverts() public {
        vm.prank(stranger);
        vm.expectRevert(); // no balance / allowance: mock reverts on underflow
        streams.create(recipient, IERC20(address(token)), DEPOSIT, start, end);
    }

    function test_reentrancyDuringWithdrawIsBlocked() public {
        ReentrantToken evil = new ReentrantToken();
        evil.mint(sender, DEPOSIT);
        vm.startPrank(sender);
        evil.approve(address(streams), DEPOSIT);
        uint256 id = streams.create(recipient, IERC20(address(evil)), DEPOSIT, start, end);
        vm.stopPrank();

        evil.arm(IStreamsLike(address(streams)), id);
        vm.warp(end);
        vm.prank(recipient);
        // The nested withdraw hits the lock, the token transfer fails and the whole call reverts.
        vm.expectRevert();
        streams.withdraw(id, 100);

        assertEq(streams.getStream(id).withdrawn, 0, "state rolled back");
    }

    // ------------------------------------------------- cancel with a blocked recipient

    function _createBlocklisted() internal returns (BlocklistToken t, uint256 id) {
        t = new BlocklistToken();
        t.mint(sender, DEPOSIT);
        vm.startPrank(sender);
        t.approve(address(streams), DEPOSIT);
        id = streams.create(recipient, IERC20(address(t)), DEPOSIT, start, end);
        vm.stopPrank();
    }

    function test_blockedRecipientCannotHoldTheSendersRefund() public {
        (BlocklistToken t, uint256 id) = _createBlocklisted();
        vm.warp(start + DURATION / 4);
        t.setBlocked(recipient, true);

        vm.expectEmit(address(streams));
        emit TokenStreams.PayoutDeferred(id, recipient, DEPOSIT / 4);
        vm.expectEmit(address(streams));
        emit TokenStreams.Cancelled(id, 0, DEPOSIT - DEPOSIT / 4);
        vm.prank(sender);
        streams.cancel(id);

        assertEq(t.balanceOf(sender), DEPOSIT - DEPOSIT / 4, "refunded");
        assertEq(t.balanceOf(address(streams)), DEPOSIT / 4, "the recipient's share is kept");
        assertEq(streams.remainingBalance(id), DEPOSIT / 4);
    }

    function test_deferredPayoutStopsGrowingAndCanBeWithdrawnLater() public {
        (BlocklistToken t, uint256 id) = _createBlocklisted();
        vm.warp(start + DURATION / 2);
        vm.prank(recipient);
        streams.withdraw(id, DEPOSIT / 8);
        t.setBlocked(recipient, true);
        vm.prank(sender);
        streams.cancel(id);

        uint256 owed = DEPOSIT / 2 - DEPOSIT / 8;
        assertEq(streams.withdrawable(id), owed);
        vm.warp(end + 1);
        assertEq(streams.withdrawable(id), owed, "nothing unlocks after the cancellation");

        t.setBlocked(recipient, false);
        vm.prank(recipient);
        streams.withdraw(id, owed);
        assertEq(t.balanceOf(recipient), DEPOSIT / 2);
        assertEq(t.balanceOf(address(streams)), 0);
        vm.expectRevert(TokenStreams.StreamNotFound.selector);
        streams.getStream(id);
    }

    function test_cancelAgainRetriesTheDeferredPayoutWithoutASecondRefund() public {
        (BlocklistToken t, uint256 id) = _createBlocklisted();
        vm.warp(start + DURATION / 4);
        t.setBlocked(recipient, true);
        vm.startPrank(sender);
        streams.cancel(id);
        vm.warp(end);
        streams.cancel(id); // still blocked: nothing moves
        assertEq(t.balanceOf(sender), DEPOSIT - DEPOSIT / 4);
        assertEq(streams.remainingBalance(id), DEPOSIT / 4);

        t.setBlocked(recipient, false);
        streams.cancel(id);
        vm.stopPrank();
        assertEq(t.balanceOf(recipient), DEPOSIT / 4);
        assertEq(t.balanceOf(sender), DEPOSIT - DEPOSIT / 4);
        assertEq(t.balanceOf(address(streams)), 0);
    }

    function test_blockedSenderMakesCancelRevertButNotWithdraw() public {
        (BlocklistToken t, uint256 id) = _createBlocklisted();
        vm.warp(start + DURATION / 4);
        t.setBlocked(sender, true);

        vm.startPrank(recipient);
        vm.expectRevert(SafeTransferLib.TransferFailed.selector);
        streams.cancel(id);
        streams.withdraw(id, DEPOSIT / 4);
        vm.warp(end);
        streams.withdraw(id, DEPOSIT - DEPOSIT / 4);
        vm.stopPrank();
        assertEq(t.balanceOf(recipient), DEPOSIT);
    }

    // ---------------------------------------------------------------- fuzzing

    function testFuzz_streamedIsMonotonicAndBounded(
        uint96 deposit,
        uint32 duration,
        uint32 t1,
        uint32 t2
    ) public {
        deposit = uint96(bound(deposit, 1, 1_000_000e18));
        duration = uint32(bound(duration, 1, 365 days));
        token.mint(sender, deposit);
        vm.startPrank(sender);
        token.approve(address(streams), type(uint256).max);
        uint256 id = streams.create(
            recipient, IERC20(address(token)), deposit, start, start + uint40(duration)
        );
        vm.stopPrank();

        (t1, t2) = t1 <= t2 ? (t1, t2) : (t2, t1);
        vm.warp(start + t1);
        uint256 a = streams.streamedAmount(id);
        vm.warp(start + t2);
        uint256 b = streams.streamedAmount(id);

        assertLe(a, b, "monotonic");
        assertLe(b, deposit, "bounded");
    }

    function testFuzz_cancelConservesFunds(uint96 deposit, uint32 elapsed, uint96 withdrawPart)
        public
    {
        deposit = uint96(bound(deposit, 1, 1_000_000e18));
        token.mint(sender, deposit);
        vm.startPrank(sender);
        token.approve(address(streams), type(uint256).max);
        uint256 senderBefore = token.balanceOf(sender);
        uint256 id = streams.create(recipient, IERC20(address(token)), deposit, start, end);
        vm.stopPrank();

        vm.warp(start + bound(elapsed, 0, DURATION + 10));
        uint256 available = streams.withdrawable(id);
        if (available > 0) {
            uint256 part = bound(withdrawPart, 1, available);
            vm.prank(recipient);
            streams.withdraw(id, part);
        }

        // The stream may already be fully paid out and deleted.
        try streams.getStream(id) returns (TokenStreams.Stream memory) {
            vm.prank(sender);
            streams.cancel(id);
        } catch {}

        assertEq(token.balanceOf(address(streams)), 0, "nothing left in the contract");
        assertEq(
            token.balanceOf(recipient) + token.balanceOf(sender),
            senderBefore,
            "recipient + sender hold exactly the deposit"
        );
    }
}
