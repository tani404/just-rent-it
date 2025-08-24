// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721URIStorage} from "lib/openzeppelin-contracts/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {Ownable} from "lib/openzeppelin-contracts/contracts/access/Ownable.sol";
import {IERC4907} from "src/extension/IERC4907.sol";
import {ERC721} from "lib/openzeppelin-contracts/contracts/token/ERC721/ERC721.sol";
import {AutomationCompatibleInterface} from "lib/chainlink-brownie-contracts/contracts/src/v0.8/automation/interfaces/AutomationCompatibleInterface.sol";
import {ReentrancyGuard} from "lib/openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";

contract JustRentIt is ERC721URIStorage, IERC4907, Ownable, AutomationCompatibleInterface, ReentrancyGuard {
    error RentIt_ZeroIsAnInvalidInputForThisField();
    error RentIt_NotTheOwner();
    error RentIt_NotAvailable();
    error RentIt_InvalidTokenId();
    error RentIt_NotListed();
    error RentIt_PaymentAmountIsNotAccurate();
    error RentIt_TransactionFailure();
    error RentIt_UpkeepNotNeeded();
    error RentIt_InvalidAmount();

    enum RentalStatus{
        Available,
        Rented
    }

    struct UserInfo{
        address user;
        uint64 expires;
    }

    struct Item{
        uint256 tokenId;
        address owner;
        uint256 pricePerHour;
        RentalStatus status;
        bool listed;
        uint64 rentedUntil;
        address currentRental;
    }

    uint256 private nextId;
    uint256[] private activeRentals;

    mapping(uint256 tokenId => Item) public items;
    mapping(address owner => uint256[]) public ownerToListedItem;
    mapping(address user => uint256[]) public userToRentedItem;
    mapping(uint256 => UserInfo) private users;
    mapping(uint256 tokenId => uint256 amount) private escrow;
    mapping(address owner => uint256 earnings) public ownerEarnings;


    event ItemListed(uint256 tokenId, address owner, uint256 pricePerHour);
    event ItemUnlisted(uint256 tokenId, address owner);
    event ItemRented(uint256 tokenId, address user, uint256 durationHours, uint256 expiry);
    event RentalExpired(uint256 tokenId, address payoutTo, uint256 amount);
    event UserUpdated(uint256 tokenId, address user, uint256 expires);
    event Withdrawn(address owner, uint256 amount);

    constructor() ERC721("JustRentIt", "JRT") Ownable(msg.sender){
        nextId = 1;
    }

    modifier onlyItemOwner(uint256 tokenId){
        if(items[tokenId].owner == address(0)){
            revert RentIt_InvalidTokenId();
        }
        if(ownerOf(tokenId)!=msg.sender){
            revert RentIt_NotTheOwner();
        }
        _;
    }

    modifier notRented(uint256 tokenId){
        if(items[tokenId].owner == address(0)){
            revert RentIt_InvalidTokenId();
        }
        if(items[tokenId].status == RentalStatus.Rented){
            revert RentIt_NotAvailable();
        }
        _;
    }

    function mintNft(string memory uri, uint256 pricePerHour) external returns(uint256 tokenId){
        if(pricePerHour == 0){
            revert RentIt_ZeroIsAnInvalidInputForThisField();
        }
        tokenId = nextId++;
        _safeMint(msg.sender, tokenId); 
        _setTokenURI(tokenId, uri);

        items[tokenId] = Item({
            tokenId: tokenId,
            owner: msg.sender,
            pricePerHour: pricePerHour,
            status: RentalStatus.Available,
            listed: true,
            rentedUntil: 0,
            currentRental: address(0)
        });

        ownerToListedItem[msg.sender].push(tokenId);
        emit ItemListed(tokenId, msg.sender, pricePerHour);
    }

    function listItem(uint256 tokenId, uint256 pricePerHour) external onlyItemOwner(tokenId) notRented(tokenId){
        if(pricePerHour == 0){
            revert RentIt_ZeroIsAnInvalidInputForThisField();
        }
        Item storage i = items[tokenId];
        i.pricePerHour = pricePerHour;
        i.listed = true;
        i.status = RentalStatus.Available;
        
        emit ItemListed(tokenId, msg.sender, pricePerHour);
    }

    function unlistNft(uint256 tokenId) external onlyItemOwner(tokenId) notRented(tokenId){
        Item storage i = items[tokenId];
        i.listed = false;
        emit ItemUnlisted(tokenId, msg.sender);
    }

    function rentNft(uint256 tokenId, uint256 durationHours, uint256 amount) external payable notRented(tokenId){
        if(durationHours == 0){
            revert RentIt_ZeroIsAnInvalidInputForThisField();
        }
        if(items[tokenId].owner == address(0)){
            revert RentIt_InvalidTokenId();
        }

        Item storage i = items[tokenId];

        if(!i.listed){
            revert RentIt_NotListed();
        }

        uint256 requiredPayment = i.pricePerHour * durationHours;
        if(amount != requiredPayment || msg.value != requiredPayment){
            revert RentIt_PaymentAmountIsNotAccurate();
        }

        escrow[tokenId] += msg.value;

        uint64 expiry = uint64(block.timestamp + durationHours * 1 hours);
        i.status = RentalStatus.Rented;
        //i.listed = false;
        i.rentedUntil = expiry;
        i.currentRental = msg.sender;

        userToRentedItem[msg.sender].push(tokenId);

        bool alreadyActive;
        uint256 activeRentalslength = activeRentals.length;
        for(uint256 index = 0; index < activeRentalslength; index++){
            if(activeRentals[index] == tokenId){
                alreadyActive = true;
                break;
            }
        }
        if(!alreadyActive){
            activeRentals.push(tokenId);
        }

        _setUser(tokenId, msg.sender, expiry);

        emit ItemRented(tokenId, msg.sender, durationHours, expiry);
    }

    function checkUpkeep(bytes memory /* checkData */)
        public
        view
        override
        returns (bool upkeepNeeded, bytes memory performData)
    {   
        uint256 len = activeRentals.length;
        for (uint256 index = 0; index < len; index++){
            uint256 tokenId = activeRentals[index];
            Item memory i = items[tokenId];
            if(i.status == RentalStatus.Rented && block.timestamp >= i.rentedUntil){
                return (true, abi.encode(tokenId));
            }
        }
        return (false, bytes(""));
    }

    function performUpkeep(bytes calldata /* performData */) external override {
        (bool upkeepNeeded, bytes memory performData) = checkUpkeep("");
        if(!upkeepNeeded){
            revert RentIt_UpkeepNotNeeded();
        }

        if(performData.length == 0){
            revert RentIt_InvalidTokenId(); 
        }

        uint256 tokenId = abi.decode(performData, (uint256));

        if(items[tokenId].owner == address(0)){
            revert RentIt_InvalidTokenId();
        }
        _handleExpiry(tokenId);
    }

    function _handleExpiry(uint256 tokenId) internal {
        Item storage i = items[tokenId];
        if(i.status != RentalStatus.Rented || block.timestamp < i.rentedUntil){
            revert RentIt_UpkeepNotNeeded();
        }

        _setUser(tokenId, address(0), 0);

        uint256 amount = escrow[tokenId];
        address payoutTo = ownerOf(tokenId);

        i.status = RentalStatus.Available;
        i.rentedUntil = 0;
        i.currentRental = address(0);

        if(amount > 0){
            escrow[tokenId] = 0;
            ownerEarnings[payoutTo] += amount;
        }

        emit RentalExpired(tokenId, payoutTo, amount);

        _removeActiveRentals(tokenId);
    }

    function _removeActiveRentals(uint256 tokenId) internal{
        uint256 len = activeRentals.length;
        for(uint256 i = 0; i < len; i++){
            if(activeRentals[i] == tokenId){
                activeRentals[i] = activeRentals[len-1];
                activeRentals.pop();
                break;
            }
        }
    }

    function withdraw() external nonReentrant {
        uint256 amount = ownerEarnings[msg.sender];
        if (amount == 0) {
            revert RentIt_InvalidAmount();
        }
        ownerEarnings[msg.sender] = 0;
        (bool success, ) = payable(msg.sender).call{value: amount}("");
        if (!success) {
            revert RentIt_TransactionFailure();
        }
        emit Withdrawn(msg.sender, amount);
    }

    function getRemainingTime(uint256 tokenId) external view returns (uint256) {
        Item storage i = items[tokenId];
        return i.rentedUntil>block.timestamp ? i.rentedUntil-block.timestamp : 0;
    }

    function getItem(uint256 tokenId) external view returns (Item memory) {
        return items[tokenId];
    }

    function isAvailable(uint256 tokenId) external view returns (bool) {
        return items[tokenId].status == RentalStatus.Available;
    }

    function getEscrow(uint256 tokenId) external view returns(uint256) {
        return escrow[tokenId];
    }

    function getOwnerEarnings(address owner) external view returns(uint256){
        return ownerEarnings[owner];
    }

    function getActiveRentals(uint256 index) external view returns(uint256){
        return activeRentals[index];
    }

    function getActiveRentalsLength() external view returns(uint256){
        return activeRentals.length;
    }

    function setUser(uint256 tokenId, address user, uint64 expires) external override onlyItemOwner(tokenId) {
        _setUser(tokenId, user, expires);

        Item storage i = items[tokenId];
        i.currentRental = user;
        i.rentedUntil = expires;
        i.status = (user != address(0) && expires > block.timestamp)
        ? RentalStatus.Rented 
        : RentalStatus.Available;
    }

    function userExpires(uint256 tokenId) external view override returns (uint256) {
        return users[tokenId].expires;
    }

    function userOf(uint256 tokenId) public view override returns (address){
        if(users[tokenId].expires > block.timestamp){
            return users[tokenId].user;
        } else {
            return address(0);
        }
    }

    function _setUser(uint256 tokenId, address user, uint64 expires) internal {
        users[tokenId] = UserInfo(user, expires);
        emit UserUpdated(tokenId, user, expires);
    }
}



//struct item{}
//enum{available, rented}
//mappings: uint256 => Items(items); address => RentedItem(userToItemRented); address => ItemListed(ownerToListedItem)
//events: item listed, item rented, rental expired
//functions: mintNft(), rentNft(), listItem(), unlistItem()
//getters: getRemainingTime(), getItem(), isAvailable()