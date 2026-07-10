// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

/**
 * @title IRelayer
 * @notice Интерфейс контракта-ретранслятора мета-транзакций
 *
 * @dev Relayer позволяет пользователям без ETH выполнять действия в SIPoD.
 *      Пользователь подписывает вызов функции, Relayer отправляет его в блокчейн,
 *      оплачивая газ. SIPoD видит оригинального отправителя через _msgSender().
 *
 *      Поток:
 *      1. Пользователь создаёт подпись: keccak256(abi.encode(nonce, target, data, deadline))
 *      2. Relayer.forward() проверяет подпись и вызывает target.call(data)
 *      3. SIPoD (через ERC2771Context) видит _msgSender() = пользователь
 *
 *      Защиты:
 *      - nonce: защита от повторного выполнения (replay attack)
 *      - deadline: защита от слишком старых подписей
 *      - EIP-712: типизированные данные для читаемых подписей в кошельках
 */
interface IRelayer {
    /* ========== СТРУКТУРЫ ========== */
    /**
     * @notice Запрос на выполнение мета-транзакции
     * @dev Подписывается пользователем по EIP-712
     * @param from     Адрес пользователя (кто подписал)
     * @param to       Целевой контракт (SIPoD)
     * @param data     Данные вызова функции (например, abi.encodeCall(SIPoD.acceptShipment, id))
     * @param nonce    Счётчик для защиты от повторов
     * @param deadline Крайний срок действия подписи (timestamp)
     */
    struct ForwardRequest {
        address from;
        address to;
        bytes data;
        uint256 nonce;
        uint256 deadline;
    }

    /* ========== ОШИБКИ ========== */
    /// @notice Неверная подпись: восстановленный адрес не совпадает с from
    error InvalidSignature(address expected, address recovered);

    /// @notice Срок действия подписи истёк
    error RequestExpired(uint256 deadline, uint256 current);

    /// @notice Неверный nonce (ожидался другой)
    error InvalidNonce(uint256 expected, uint256 actual);

    /// @notice Вызов целевого контракта завершился ошибкой
    error ForwardFailed(bytes reason);

    /* ========== СОБЫТИЯ ========== */
    /**
     * @notice Мета-транзакция успешно выполнена
     * @param from     Адрес пользователя, подписавшего запрос
     * @param to       Целевой контракт
     * @param nonce    Использованный nonce
     * @param success  Успешно ли выполнился вызов
     */
    event Forwarded(
        address indexed from,
        address indexed to,
        uint256 nonce,
        bool success
    );

    /* ========== ФУНКЦИИ ========== */
    /**
     * @notice Выполнить подписанную мета-транзакцию
     * @param _request  Структура запроса
     * @param _signature Подпись пользователя (EIP-712)
     * @return success true если вызов выполнен успешно
     * @dev Проверяет подпись, nonce, deadline, затем вызывает _request.to.call(_request.data)
     */
    function forward(
        ForwardRequest calldata _request,
        bytes calldata _signature
    ) external returns (bool success);

    /**
     * @notice Получить nonce для пользователя
     * @param _user Адрес пользователя
     * @return Текущий nonce (следующий ожидаемый)
     */
    function nonces(address _user) external view returns (uint256);

    /**
     * @notice Проверить, был ли уже выполнен запрос с таким хэшем
     * @param _hash Хэш запроса
     * @return true если уже выполнен
     */
    function executed(bytes32 _hash) external view returns (bool);

    /**
     * @notice Получить хэш запроса для EIP-712 подписи
     * @param _request Структура запроса
     * @return Хэш, который должен быть подписан пользователем
     * @dev Используется фронтендом для формирования подписи
     */
    function getRequestHash(ForwardRequest calldata _request) external view returns (bytes32);

    /**
     * @notice EIP-712 разделитель домена
     * @return Разделитель (domain separator) для подписей
     */
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}