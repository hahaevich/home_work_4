// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import "forge-std/Script.sol";
import "../src/SIPoD.sol";
import "../src/Relayer.sol";
import "../src/InventoryToken.sol";
import "../src/InventoryTokenFactory.sol";

/**
 * @title DeployLocal
 * @notice Скрипт деплоя всей системы в локальную сеть
 *
 * @dev Порядок деплоя:
 *      1. Relayer — ретранслятор мета-транзакций
 *      2. SIPoD — логический контракт + прокси с инициализацией
 *      3. InventoryToken — шаблон для клонирования
 *      4. InventoryTokenFactory — фабрика токенов
 *      5. Привязка фабрики к SIPoD
 *
 *      Использование:
 *      forge script script/DeployLocal.s.sol --rpc-url local --broadcast -vvvv
 */
contract DeployLocal is Script {
    function run() external {
        // Берём приватный ключ из переменной окружения или используем дефолтный
        uint256 key = vm.envOr("PRIVATE_KEY", uint256(0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80));
        address deployer = vm.addr(key);

        console.log("Deployer:", deployer);
        console.log("");

        vm.startBroadcast(key);

        // ============================================================
        // 1. Деплой Relayer
        // ============================================================
        Relayer relayer = new Relayer("SIPoD Relayer", "1");
        console.log("Relayer deployed at:", address(relayer));

        // ============================================================
        // 2. Деплой SIPoD через UUPS-прокси
        // ============================================================
        // 2a. Логический контракт (implementation)
        SIPoD sipodImpl = new SIPoD();

        // 2b. Данные для инициализации: завод = deployer, trusted forwarder = Relayer
        bytes memory initData = abi.encodeCall(
            SIPoD.initialize,
            (deployer, address(relayer))
        );

        // 2c. Прокси с делегированием инициализации
        ERC1967Proxy proxy = new ERC1967Proxy(address(sipodImpl), initData);
        SIPoD sipod = SIPoD(address(proxy));
        console.log("SIPoD proxy deployed at:", address(sipod));
        console.log("SIPoD implementation at:", address(sipodImpl));

        // ============================================================
        // 3. Деплой шаблона токена запасов
        // ============================================================
        InventoryToken tokenImpl = new InventoryToken();
        console.log("InventoryToken implementation at:", address(tokenImpl));

        // ============================================================
        // 4. Деплой фабрики токенов
        // ============================================================
        InventoryTokenFactory factory = new InventoryTokenFactory(address(tokenImpl));
        console.log("TokenFactory deployed at:", address(factory));

        // ============================================================
        // 5. Привязка фабрики к SIPoD
        // ============================================================
        sipod.setTokenFactory(address(factory));
        console.log("TokenFactory linked to SIPoD");

        vm.stopBroadcast();

        // ============================================================
        // Итоговая сводка
        // ============================================================
        console.log("");
        console.log("========================================");
        console.log("Deployment complete!");
        console.log("========================================");
        console.log("SIPoD:           ", address(sipod));
        console.log("Relayer:         ", address(relayer));
        console.log("TokenFactory:    ", address(factory));
        console.log("TokenImpl:       ", address(tokenImpl));
        console.log("========================================");
    }
}

/**
 * @title ERC1967Proxy
 * @notice Минимальный прокси для UUPS-контрактов
 * @dev Хранит адрес implementation в неизменяемой переменной.
 *      При создании делегирует вызов инициализации (_data).
 *      Все последующие вызовы перенаправляет на implementation.
 */
contract ERC1967Proxy {
    /// @notice Адрес логического контракта (неизменяемый)
    address private immutable _implementation;

    /**
     * @notice Создаёт прокси и инициализирует контракт
     * @param _impl Адрес логического контракта
     * @param _data Данные для инициализации (обычно вызов initialize)
     */
    constructor(address _impl, bytes memory _data) {
        _implementation = _impl;
        // Делегируем вызов инициализации
        (bool success, ) = _impl.delegatecall(_data);
        require(success, "Proxy: init failed");
    }

    /**
     * @notice Перенаправляет все вызовы на логический контракт
     */
    fallback() external payable {
        address impl = _implementation;
        assembly {
            // Копируем calldata
            calldatacopy(0, 0, calldatasize())
            // Делегируем вызов
            let result := delegatecall(gas(), impl, 0, calldatasize(), 0, 0)
            // Копируем возвращённые данные
            returndatacopy(0, 0, returndatasize())
            switch result
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}