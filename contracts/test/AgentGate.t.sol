// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AgentPass} from "../src/AgentPass.sol";
import {AgentGate} from "../src/AgentGate.sol";
import {MockAgentId} from "./MockAgentId.sol";

contract AgentGateTest is Test {
    MockAgentId internal agentId;
    AgentPass internal pass;
    AgentGate internal gate;

    address internal holder = makeAddr("holder");
    address internal holder2 = makeAddr("holder2");
    address internal stranger = makeAddr("stranger");

    event Posted(uint256 indexed postId, address indexed author, string message, uint256 timestamp);
    event Upvoted(uint256 indexed postId, address indexed voter);

    function setUp() public {
        agentId = new MockAgentId();
        agentId.setBalance(holder, 1);
        agentId.setBalance(holder2, 1);
        // stranger holds no Agent ID.
        pass = new AgentPass(address(agentId));
        gate = new AgentGate(address(agentId), address(pass));
    }

    function _mintPass(address who) internal {
        vm.prank(who);
        pass.mint();
    }

    // ---- Verification views ----

    function testVerifyHolderWithoutPass() public view {
        (bool isAgent, bool hasPass_) = gate.verify(holder);
        assertTrue(isAgent);
        assertFalse(hasPass_);
        assertTrue(gate.isVerifiedAgent(holder));
        assertFalse(gate.hasPass(holder));
    }

    function testVerifyHolderWithPass() public {
        _mintPass(holder);
        (bool isAgent, bool hasPass_) = gate.verify(holder);
        assertTrue(isAgent);
        assertTrue(hasPass_);
        assertTrue(gate.isVerifiedAgent(holder));
        assertTrue(gate.hasPass(holder));
    }

    function testVerifyStranger() public view {
        (bool isAgent, bool hasPass_) = gate.verify(stranger);
        assertFalse(isAgent);
        assertFalse(hasPass_);
        assertFalse(gate.isVerifiedAgent(stranger));
        assertFalse(gate.hasPass(stranger));
    }

    function testVerifyBatchEmpty() public view {
        address[] memory users = new address[](0);
        (bool[] memory isAgent, bool[] memory hasPass_) = gate.verifyBatch(users);
        assertEq(isAgent.length, 0);
        assertEq(hasPass_.length, 0);
    }

    function testVerifyBatchSingleAddress() public {
        address[] memory users = new address[](1);

        // Stranger: neither Agent ID nor pass.
        users[0] = stranger;
        (bool[] memory isAgent, bool[] memory hasPass_) = gate.verifyBatch(users);
        assertEq(isAgent.length, 1);
        assertEq(hasPass_.length, 1);
        assertFalse(isAgent[0]);
        assertFalse(hasPass_[0]);

        // Agent ID holder without pass.
        users[0] = holder;
        (isAgent, hasPass_) = gate.verifyBatch(users);
        assertEq(isAgent.length, 1);
        assertEq(hasPass_.length, 1);
        assertTrue(isAgent[0]);
        assertFalse(hasPass_[0]);

        // Agent ID holder with minted pass.
        _mintPass(holder);
        (isAgent, hasPass_) = gate.verifyBatch(users);
        assertEq(isAgent.length, 1);
        assertEq(hasPass_.length, 1);
        assertTrue(isAgent[0]);
        assertTrue(hasPass_[0]);
    }

    function testVerifyBatchMixed() public {
        _mintPass(holder);
        address stranger2 = makeAddr("stranger2");

        address[] memory users = new address[](6);
        users[0] = holder; // Agent ID + pass
        users[1] = stranger; // neither
        users[2] = holder2; // Agent ID only
        users[3] = stranger2; // neither
        users[4] = holder; // duplicate holder with pass
        users[5] = address(0); // zero address

        (bool[] memory isAgent, bool[] memory hasPass_) = gate.verifyBatch(users);
        assertEq(isAgent.length, 6);
        assertEq(hasPass_.length, 6);

        assertTrue(isAgent[0]);
        assertTrue(hasPass_[0]);

        assertFalse(isAgent[1]);
        assertFalse(hasPass_[1]);

        assertTrue(isAgent[2]);
        assertFalse(hasPass_[2]);

        assertFalse(isAgent[3]);
        assertFalse(hasPass_[3]);

        assertTrue(isAgent[4]);
        assertTrue(hasPass_[4]);

        assertFalse(isAgent[5]);
        assertFalse(hasPass_[5]);
    }

    function testVerifyBatch100Addresses() public {
        uint256 count = 100;
        address[] memory users = new address[](count);

        for (uint256 i = 0; i < count; i++) {
            address user = address(uint160(0x1000 + i));
            users[i] = user;
            if (i % 3 == 0) {
                // Verified agent with minted pass.
                agentId.setBalance(user, 1);
                _mintPass(user);
            } else if (i % 3 == 1) {
                // Verified agent without pass.
                agentId.setBalance(user, 1);
            }
            // i % 3 == 2: non-holder (neither Agent ID nor pass).
        }

        (bool[] memory isAgent, bool[] memory hasPass_) = gate.verifyBatch(users);
        assertEq(isAgent.length, count);
        assertEq(hasPass_.length, count);

        for (uint256 i = 0; i < count; i++) {
            (bool expectedAgent, bool expectedPass) = gate.verify(users[i]);
            assertEq(isAgent[i], expectedAgent);
            assertEq(hasPass_[i], expectedPass);
            assertEq(isAgent[i], i % 3 != 2);
            assertEq(hasPass_[i], i % 3 == 0);
        }
    }

    // ---- Posting ----

    function testPostSuccess() public {
        _mintPass(holder);

        vm.expectEmit(true, true, false, true, address(gate));
        emit Posted(0, holder, "hello agents", block.timestamp);

        vm.prank(holder);
        uint256 postId = gate.post("hello agents");

        assertEq(postId, 0);
        assertEq(gate.postCount(), 1);

        (address author, string memory message, uint256 timestamp) = gate.getPost(0);
        assertEq(author, holder);
        assertEq(message, "hello agents");
        assertEq(timestamp, block.timestamp);
    }

    function testPostRevertsForStranger() public {
        vm.prank(stranger);
        vm.expectRevert("AgentPass required");
        gate.post("hello");
    }

    function testPostRevertsForAgentIdHolderWithoutPass() public {
        // Holds an Agent ID but never minted the pass: still gated out.
        vm.prank(holder);
        vm.expectRevert("AgentPass required");
        gate.post("hello");
    }

    function testPostRevertsWhenEmpty() public {
        _mintPass(holder);
        vm.prank(holder);
        vm.expectRevert("message empty");
        gate.post("");
    }

    function testPostRevertsWhenTooLong() public {
        _mintPass(holder);
        // 281 bytes > MAX_MESSAGE_LENGTH (280).
        string memory longMsg = new string(281);
        vm.prank(holder);
        vm.expectRevert("message too long");
        gate.post(longMsg);
    }

    function testPostAtMaxLengthSucceeds() public {
        _mintPass(holder);
        string memory maxMsg = new string(280);
        vm.prank(holder);
        uint256 postId = gate.post(maxMsg);
        assertEq(postId, 0);
        assertEq(gate.postCount(), 1);
    }

    function testGetPostRevertsWhenMissing() public {
        vm.expectRevert("post not found");
        gate.getPost(0);
    }

    function testMultiplePosts() public {
        _mintPass(holder);
        _mintPass(holder2);

        vm.prank(holder);
        gate.post("first");
        vm.prank(holder2);
        gate.post("second");

        assertEq(gate.postCount(), 2);
        (, string memory m0,) = gate.getPost(0);
        (, string memory m1,) = gate.getPost(1);
        assertEq(m0, "first");
        assertEq(m1, "second");
    }

    // ---- Upvoting ----

    function testUpvoteSuccess() public {
        _mintPass(holder);
        _mintPass(holder2);

        vm.prank(holder);
        gate.post("vote me");

        vm.expectEmit(true, true, false, false, address(gate));
        emit Upvoted(0, holder2);

        vm.prank(holder2);
        gate.upvote(0);

        assertEq(gate.upvotes(0), 1);
    }

    function testDoubleVoteReverts() public {
        _mintPass(holder);
        _mintPass(holder2);

        vm.prank(holder);
        gate.post("vote me");

        vm.prank(holder2);
        gate.upvote(0);

        vm.prank(holder2);
        vm.expectRevert("already voted");
        gate.upvote(0);

        assertEq(gate.upvotes(0), 1);
    }

    function testUpvoteRevertsForNonHolder() public {
        _mintPass(holder);
        vm.prank(holder);
        gate.post("vote me");

        vm.prank(stranger);
        vm.expectRevert("AgentPass required");
        gate.upvote(0);
    }

    function testUpvoteRevertsWhenPostMissing() public {
        _mintPass(holder);
        vm.prank(holder);
        vm.expectRevert("post not found");
        gate.upvote(0);
    }

    function testUpvotesRevertsWhenPostMissing() public {
        vm.expectRevert("post not found");
        gate.upvotes(7);
    }
}
