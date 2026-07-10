// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title IInventoryToken
 * @notice Интерфейс токена запасов с поддержкой permit (ERC-2612)
 *
 * @dev Каждый токен представляет конкретную номенклатуру товара:
 *      "Сталь 09Г2С", "Медная катанка 8мм", "Прокат листовой 2мм".
 *
 *      Токен используется для:
 *      - Учёта запасов на складе (mint при приёмке, burn при списании)
 *      - Бесшовных платежей через permit (подпись + transferFrom в одной транзакции)
 *
 *      Наследует IERC20 (стандартный токен) и IERC20Permit (газлесс-одобрение).
 */
interface IInventoryToken is IERC20, IERC20Permit {
    /* ========== ОШИБКИ ========== */
    /// @notice Вызывающий не является заводом (владельцем токена)
    error NotFactory(address caller);

    /// @notice Нельзя заминтить нулевое количество токенов
    error ZeroAmount();

    /* ========== ФУНКЦИИ ========== */
    /**
     * @notice Адрес завода, выпустившего токен
     * @return Адрес, который имеет право минтить и жечь токены
     */
    function factory() external view returns (address);

    /**
     * @notice Номенклатура товара, которую представляет токен
     * @return Строка с названием номенклатуры (например, "Сталь 09Г2С")
     */
    function nomenclature() external view returns (string memory);

    /**
     * @notice Выпустить токены (поставка принята, запасы увеличены)
     * @param _to     Адрес получателя (обычно склад завода)
     * @param _amount Количество токенов (соответствует количеству товара)
     * @dev Только завод. Вызывается при успешной приёмке поставки.
     */
    function mint(address _to, uint256 _amount) external;

    /**
     * @notice Сжечь токены (списание в производство)
     * @param _from   Адрес, с которого списываются токены
     * @param _amount Количество токенов
     * @dev Только завод. Вызывается при передаче сырья в цех.
     */
    function burn(address _from, uint256 _amount) external;

    /**
     * @notice Инициализировать токен
     * @param _name          Название токена (например, "Steel 09G2S")
     * @param _symbol        Символ токена (например, "STL09G2S")
     * @param _factory       Адрес завода-владельца
     * @param _nomenclature  Номенклатура товара
     * @dev Вызывается один раз после клонирования через Factory.
     */
    function initialize(
        string calldata _name,
        string calldata _symbol,
        address _factory,
        string calldata _nomenclature
    ) external;

    /* ========== СОБЫТИЯ ========== */
    /**
     * @notice Выпущены новые токены (принята поставка)
     * @param supplier   Адрес поставщика, от которого пришёл товар
     * @param recipient  Адрес получателя токенов
     * @param amount     Количество выпущенных токенов
     * @param shipmentId ID поставки, по которой выпущены токены
     */
    event InventoryMinted(
        address indexed supplier,
        address indexed recipient,
        uint256 amount,
        bytes32 indexed shipmentId
    );

    /**
     * @notice Сожжены токены (списание в производство)
     * @param spender Адрес, инициировавший списание
     * @param amount  Количество сожжённых токенов
     * @param purpose Назначение списания (например, "Цех №3, заказ 456")
     */
    event InventoryBurned(
        address indexed spender,
        uint256 amount,
        string purpose
    );
}