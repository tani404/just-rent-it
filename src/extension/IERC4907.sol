//SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "lib/openzeppelin-contracts/contracts/token/ERC721/IERC721.sol";

interface IERC4907 is IERC721{
    event UpdateUser(uint256 tokenId, address indexed user, uint64 expires);
    
    function setUser(uint256 tokenId, address user, uint64 expires) external;

    function userOf(uint256 tokenId) external view returns (address);

    function userExpires(uint256 tokenId) external view returns (uint256);
}