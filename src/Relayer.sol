// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import "./IRelayer.sol";

/**
 * @title Relayer
 * @notice Контракт-ретранслятор мета-транзакций для SIPoD
 *
 * @dev Позволяет поставщикам и перевозчикам выполнять действия без оплаты газа.
 *      Пользователь подписывает запрос (EIP-712), Relayer отправляет его в SIPoD.
 *      SIPoD через ERC2771Context видит _msgSender() = пользователь (from).
 *
 *      Газ-оптимизации:
 *      - calldata для ForwardRequest (не копируется в память)
 *      - Один SLOAD для nonce (mapping адрес → nonce)
 *      - ECDSA.recover вместо ecrecover (защита от signature malleability)
 *      - Проверки до вызова: сначала подпись, потом deadline, потом nonce
 */
contract Relayer is IRelayer, EIP712 {
    /* ========== КОНСТАНТЫ ========== */
    /// @notice EIP-712 тип для ForwardRequest
    bytes32 private constant _FORWARD_REQUEST_TYPEHASH = keccak256(
        "ForwardRequest(address from,address to,bytes data,uint256 nonce,uint256 deadline)"
    );

    /* ========== ХРАНИЛИЩЕ ========== */
    /// @notice Nonce для каждого пользователя
    mapping(address => uint256) private _nonces;

    /// @notice Выполненные запросы (по хэшу)
    mapping(bytes32 => bool) private _executed;

    /* ========== КОНСТРУКТОР ========== */
    /**
     * @notice Инициализация EIP-712
     * @param _name Имя домена (например, "SIPoD Relayer")
     * @param _version Версия ("1")
     */
    constructor(string memory _name, string memory _version) EIP712(_name, _version) {}

    /* ========== МЕТА-ТРАНЗАКЦИИ ========== */
    /// @inheritdoc IRelayer
    function forward(
        ForwardRequest calldata _request,
        bytes calldata _signature
    ) external override returns (bool success) {
        // Проверка подписи
        _verifySignature(_request, _signature);

        // Проверка срока действия
        uint256 currentTimestamp = block.timestamp;
        if (_request.deadline < currentTimestamp)
            revert RequestExpired(_request.deadline, currentTimestamp);

        // Проверка и инкремент nonce
        if (_request.nonce != _nonces[_request.from])
            revert InvalidNonce(_nonces[_request.from], _request.nonce);
        _nonces[_request.from]++;

        // Помечаем запрос как выполненный
        bytes32 requestHash = _hashRequest(_request);
        _executed[requestHash] = true;

        // Выполняем вызов
        (success, ) = _request.to.call(
            abi.encodePacked(_request.data, _request.from)
        );

        emit Forwarded(_request.from, _request.to, _request.nonce, success);
    }

    /* ========== ЗАПРОСЫ ========== */
    /// @inheritdoc IRelayer
    function nonces(address _user) external view override returns (uint256) {
        return _nonces[_user];
    }

    /// @inheritdoc IRelayer
    function executed(bytes32 _hash) external view override returns (bool) {
        return _executed[_hash];
    }

    /// @inheritdoc IRelayer
    function getRequestHash(ForwardRequest calldata _request) external pure override returns (bytes32) {
        return _hashRequest(_request);
    }

    /// @inheritdoc IRelayer
    function DOMAIN_SEPARATOR() external view override returns (bytes32) {
        return _domainSeparatorV4();
    }

    /* ========== ВНУТРЕННИЕ ФУНКЦИИ ========== */
    /**
     * @notice Проверяет EIP-712 подпись запроса
     * @param _request   Запрос
     * @param _signature Подпись (65 байт: r, s, v)
     * @dev Восстанавливает адрес из подписи и сравнивает с _request.from
     */
    function _verifySignature(
        ForwardRequest calldata _request,
        bytes calldata _signature
    ) private view {
        bytes32 digest = _hashTypedDataV4(_hashRequest(_request));
        address recovered = ECDSA.recover(digest, _signature);

        if (recovered != _request.from)
            revert InvalidSignature(_request.from, recovered);
    }

    /**
     * @notice Хэширует запрос в соответствии с EIP-712
     * @param _request Запрос
     * @return Хэш структуры ForwardRequest
     */
    function _hashRequest(ForwardRequest calldata _request) private pure returns (bytes32) {
        return keccak256(
            abi.encode(
                _FORWARD_REQUEST_TYPEHASH,
                _request.from,
                _request.to,
                keccak256(_request.data),
                _request.nonce,
                _request.deadline
            )
        );
    }
}