// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {TokenStreams} from "../src/TokenStreams.sol";
import {IERC20} from "../src/interfaces/IERC20.sol";
import {BlocklistToken} from "./mocks/MockERC20.sol";

/// @dev Drives random create / withdraw / cancel / block / time-travel sequences.
contract StreamsHandler is Test {
    TokenStreams public immutable streams;
    BlocklistToken public immutable token;
    address public immutable sender = address(0xA11CE);
    address public immutable recipient = address(0xB0B);
    uint256[] public ids;

    constructor(TokenStreams streams_, BlocklistToken token_) {
        streams = streams_;
        token = token_;
        token.mint(sender, type(uint128).max);
        vm.prank(sender);
        token.approve(address(streams_), type(uint256).max);
    }

    function create(uint96 amount, uint32 delay, uint32 duration) external {
        amount = uint96(bound(amount, 1, 1_000_000e18));
        delay = uint32(bound(delay, 0, 30 days));
        duration = uint32(bound(duration, 1, 365 days));
        uint40 start = uint40(block.timestamp + delay);
        vm.prank(sender);
        ids.push(streams.create(recipient, IERC20(address(token)), amount, start, start + duration));
    }

    function createWithDuration(uint96 amount, uint32 duration) external {
        amount = uint96(bound(amount, 1, 1_000_000e18));
        duration = uint32(bound(duration, 1, 365 days));
        vm.prank(sender);
        ids.push(
            streams.createWithDuration(recipient, IERC20(address(token)), amount, uint40(duration))
        );
    }

    function warp(uint32 dt) external {
        vm.warp(block.timestamp + bound(dt, 0, 90 days));
    }

    function withdraw(uint256 idSeed, uint256 amountSeed) external {
        if (ids.length == 0) return;
        uint256 id = ids[idSeed % ids.length];
        try streams.withdrawable(id) returns (uint256 available) {
            if (available == 0 || token.blocked(recipient)) return;
            vm.prank(recipient);
            streams.withdraw(id, bound(amountSeed, 1, available));
        } catch {}
    }

    function setRecipientBlocked(bool value) external {
        token.setBlocked(recipient, value);
    }

    function cancel(uint256 idSeed, bool bySender) external {
        if (ids.length == 0) return;
        uint256 id = ids[idSeed % ids.length];
        vm.prank(bySender ? sender : recipient);
        try streams.cancel(id) {} catch {}
    }

    /// @notice Sum of what every live stream still owes: deposit - withdrawn.
    function liveObligations() external view returns (uint256 total) {
        for (uint256 i = 0; i < ids.length; i++) {
            try streams.remainingBalance(ids[i]) returns (uint256 left) {
                total += left;
            } catch {}
        }
    }
}

contract StreamsInvariantTest is StdInvariant, Test {
    TokenStreams streams;
    BlocklistToken token;
    StreamsHandler handler;

    function setUp() public {
        streams = new TokenStreams();
        token = new BlocklistToken();
        handler = new StreamsHandler(streams, token);
        targetContract(address(handler));
    }

    /// The contract always holds exactly what live streams still owe.
    function invariant_balanceEqualsObligations() public view {
        assertEq(token.balanceOf(address(streams)), handler.liveObligations());
    }

    /// Nothing can be streamed out beyond the deposit.
    function invariant_recipientAndSenderNeverExceedFunds() public view {
        uint256 total = type(uint128).max;
        assertEq(
            token.balanceOf(handler.sender()) + token.balanceOf(handler.recipient())
                + token.balanceOf(address(streams)),
            total
        );
    }
}
