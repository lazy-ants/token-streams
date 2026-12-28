// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "../interfaces/IERC20.sol";

/// @notice Minimal safe ERC20 transfer helper. Handles tokens that return no value (USDT-style)
/// and reverts on tokens that return `false` or that are not contracts.
library SafeTransferLib {
    error TransferFailed();

    function safeTransfer(IERC20 token, address to, uint256 amount) internal {
        if (!trySafeTransfer(token, to, amount)) revert TransferFailed();
    }

    /// @notice Like `safeTransfer`, but reports a failure instead of reverting.
    function trySafeTransfer(IERC20 token, address to, uint256 amount) internal returns (bool) {
        return _tryCall(address(token), abi.encodeCall(IERC20.transfer, (to, amount)));
    }

    function safeTransferFrom(IERC20 token, address from, address to, uint256 amount) internal {
        if (!_tryCall(address(token), abi.encodeCall(IERC20.transferFrom, (from, to, amount)))) {
            revert TransferFailed();
        }
    }

    function _tryCall(address token, bytes memory data) private returns (bool) {
        if (token.code.length == 0) return false;
        (bool ok, bytes memory ret) = token.call(data);
        if (!ok) return false;
        if (ret.length == 0) return true;
        // Decoded as a number, because decoding a malformed bool would revert.
        return ret.length >= 32 && abi.decode(ret, (uint256)) == 1;
    }
}
