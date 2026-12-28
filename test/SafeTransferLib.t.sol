// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokenStreams} from "../src/TokenStreams.sol";
import {IERC20} from "../src/interfaces/IERC20.sol";
import {SafeTransferLib} from "../src/libraries/SafeTransferLib.sol";
import {
    BlocklistToken,
    FalseReturnToken,
    MockERC20,
    NoReturnToken,
    RawReturnToken
} from "./mocks/MockERC20.sol";

/// @dev Library functions are internal, so an external caller is needed to observe reverts.
contract Harness {
    using SafeTransferLib for IERC20;

    function send(address token, address to, uint256 amount) external {
        IERC20(token).safeTransfer(to, amount);
    }

    function trySend(address token, address to, uint256 amount) external returns (bool) {
        return IERC20(token).trySafeTransfer(to, amount);
    }

    function pull(address token, address from, uint256 amount) external {
        IERC20(token).safeTransferFrom(from, address(this), amount);
    }
}

contract SafeTransferLibTest is Test {
    Harness harness;
    address alice = makeAddr("alice");

    function setUp() public {
        harness = new Harness();
    }

    function _assertRefused(address token) internal {
        assertFalse(harness.trySend(token, alice, 1), "trySafeTransfer");
        vm.expectRevert(SafeTransferLib.TransferFailed.selector);
        harness.send(token, alice, 1);
        vm.expectRevert(SafeTransferLib.TransferFailed.selector);
        harness.pull(token, alice, 1);
    }

    function test_standardToken() public {
        MockERC20 t = new MockERC20();
        t.mint(address(harness), 10);
        harness.send(address(t), alice, 4);
        assertTrue(harness.trySend(address(t), alice, 6));
        assertEq(t.balanceOf(alice), 10);
    }

    function test_tokenWithoutReturnValue() public {
        NoReturnToken t = new NoReturnToken();
        t.mint(alice, 10);
        harness.pull(address(t), alice, 10);
        harness.send(address(t), alice, 4);
        assertTrue(harness.trySend(address(t), alice, 6));
        assertEq(t.balanceOf(alice), 10);
    }

    function test_tokenThatReturnsFalse() public {
        _assertRefused(address(new FalseReturnToken()));
    }

    function test_addressWithoutCode() public {
        _assertRefused(makeAddr("not a token"));
    }

    function test_tokenThatReverts() public {
        BlocklistToken t = new BlocklistToken();
        t.mint(address(harness), 10);
        t.setBlocked(alice, true);
        assertFalse(harness.trySend(address(t), alice, 1));
        assertEq(t.balanceOf(address(harness)), 10);
    }

    function test_malformedAnswersAreRefused() public {
        _assertRefused(address(new RawReturnToken(hex"01"))); // too short for a bool
        _assertRefused(address(new RawReturnToken(abi.encode(uint256(2))))); // not a bool
    }

    /// The whole life of a stream in a token that behaves like USDT.
    function test_streamOfATokenWithoutReturnValue() public {
        TokenStreams streams = new TokenStreams();
        NoReturnToken t = new NoReturnToken();
        t.mint(address(this), 1_000);
        uint40 start = uint40(block.timestamp);
        uint256 id = streams.create(alice, IERC20(address(t)), 1_000, start, start + 100);

        vm.warp(start + 25);
        vm.prank(alice);
        streams.withdraw(id, 100);
        vm.warp(start + 50);
        streams.cancel(id);

        assertEq(t.balanceOf(alice), 500);
        assertEq(t.balanceOf(address(this)), 500);
        assertEq(t.balanceOf(address(streams)), 0);
    }
}
