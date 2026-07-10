CREATE TABLE Goods (
    GoodsID INT PRIMARY KEY,
    Name VARCHAR(40) NOT NULL,
    International VARCHAR(40),
    [Begin] DATE,
    [End] DATE,
    Yes BIT NOT NULL,
    RF VARCHAR(20),
    Producer VARCHAR(60),
    Instructions NVARCHAR(MAX),
    Batch VARCHAR(20),
    Price DECIMAL(10,2) NOT NULL
);

CREATE TABLE Supplier (
    Seller VARCHAR(20) PRIMARY KEY,
    Address VARCHAR(60),
    Phone VARCHAR(20),
    INN VARCHAR(10),
    Sign BIT
);

CREATE TABLE SupplyInvoice (
    GoodsInvoice INT PRIMARY KEY,
    [Date] DATE NOT NULL,
    Seller VARCHAR(20) NOT NULL,
    FOREIGN KEY (Seller) REFERENCES Supplier(Seller)
);

CREATE TABLE SupplyDetail (
    GoodsInvoice INT,
    GoodsID INT,
    Quantity INT NOT NULL,
    PRIMARY KEY (GoodsInvoice, GoodsID),
    FOREIGN KEY (GoodsInvoice) REFERENCES SupplyInvoice(GoodsInvoice),
    FOREIGN KEY (GoodsID) REFERENCES Goods(GoodsID)
);

CREATE TABLE Client (
    ClientID INT PRIMARY KEY,
    Company VARCHAR(25) NOT NULL,
    Address VARCHAR(60),
    Phone VARCHAR(20),
    INNClient VARCHAR(10)
);

CREATE TABLE InvoiceBill (
    CountNumber INT PRIMARY KEY,
    DateStart DATE NOT NULL,
    Sum DECIMAL(15,2) NOT NULL,
    Cash BIT,
    Worker VARCHAR(60),
    ClientID INT NOT NULL,
    FOREIGN KEY (ClientID) REFERENCES Client(ClientID)
);

CREATE TABLE OutInvoice (
    Invoice INT PRIMARY KEY,
    CountNumber INT NOT NULL,
    GoodsInvoice INT NOT NULL,
    FOREIGN KEY (CountNumber) REFERENCES InvoiceBill(CountNumber),
    FOREIGN KEY (GoodsInvoice) REFERENCES SupplyInvoice(GoodsInvoice)
);

CREATE TABLE SaleDetail (
    Invoice INT,
    GoodsID INT,
    Quantity INT NOT NULL,
    PRIMARY KEY (Invoice, GoodsID),
    FOREIGN KEY (Invoice) REFERENCES OutInvoice(Invoice),
    FOREIGN KEY (GoodsID) REFERENCES Goods(GoodsID)
);

CREATE TABLE SalesPerson (
    SellerLastName VARCHAR(15) PRIMARY KEY,
    FirstName VARCHAR(15),
    Position VARCHAR(30)
);

CREATE TABLE SupplierGoods (
    Seller VARCHAR(20) NOT NULL,
    GoodsID INT NOT NULL,
    PRIMARY KEY (Seller, GoodsID),
    FOREIGN KEY (Seller) REFERENCES Supplier(Seller),
    FOREIGN KEY (GoodsID) REFERENCES Goods(GoodsID)
);

CREATE TABLE Stock (
    GoodsID INT NOT NULL PRIMARY KEY,
    Quantity INT NOT NULL DEFAULT 0,
    Reserved INT NOT NULL DEFAULT 0,
    LastUpdated DATETIME DEFAULT GETDATE(),
    FOREIGN KEY (GoodsID) REFERENCES Goods(GoodsID),
    CONSTRAINT CK_Stock_NonNegative CHECK (Quantity >= 0 AND Reserved >= 0)
);

CREATE TABLE StockMovement (
    MovementID INT IDENTITY(1,1) PRIMARY KEY,
    GoodsID INT NOT NULL,
    MovementType VARCHAR(20) NOT NULL,
    Quantity INT NOT NULL,
    DocumentType VARCHAR(30),
    DocumentID INT,
    MovementDate DATETIME DEFAULT GETDATE(),
    UserName VARCHAR(60) DEFAULT SUSER_NAME(),
    Comment NVARCHAR(255),
    FOREIGN KEY (GoodsID) REFERENCES Goods(GoodsID)
);
-- Триггер 1: Проверка регистрационного номера Минздрава
CREATE OR ALTER TRIGGER trg_CheckRF ON Goods
INSTEAD OF INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM inserted WHERE Yes = 1 AND (RF IS NULL OR TRIM(RF) = ''))
        THROW 50001, 'Ошибка: Лекарство, одобренное Минздравом, должно иметь регистрационный номер!', 1;
    
    INSERT INTO Goods (GoodsID, Name, International, [Begin], [End], Yes, RF, Producer, Instructions, Batch, Price)
    SELECT GoodsID, Name, International, [Begin], [End], Yes, RF, Producer, Instructions, Batch, Price FROM inserted;
END;
GO

-- Триггер 2: Автоматическая установка даты поступления
CREATE OR ALTER TRIGGER trg_SupplyDate ON SupplyInvoice
INSTEAD OF INSERT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO SupplyInvoice (GoodsInvoice, [Date], Seller)
    SELECT GoodsInvoice, ISNULL([Date], GETDATE()), Seller FROM inserted;
END;
GO

-- Триггер 3: Проверка срока годности при продаже
CREATE OR ALTER TRIGGER trg_CheckExpiryOnSale ON SaleDetail
INSTEAD OF INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (
        SELECT 1 FROM inserted i
        JOIN Goods g ON i.GoodsID = g.GoodsID
        WHERE g.[End] < GETDATE()
    ) THROW 50003, 'Ошибка: Нельзя продавать просроченный товар!', 1;
    
    INSERT INTO SaleDetail (Invoice, GoodsID, Quantity)
    SELECT Invoice, GoodsID, Quantity FROM inserted;
END;
GO

-- Триггер 4: Автозаполнение даты и продавца в счёт-фактуре
CREATE OR ALTER TRIGGER trg_InvoiceBillAuto ON InvoiceBill
INSTEAD OF INSERT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO InvoiceBill (CountNumber, DateStart, Sum, Cash, Worker, ClientID)
    SELECT 
        CountNumber,
        ISNULL(DateStart, GETDATE()),
        Sum,
        Cash,
        ISNULL(Worker, SUSER_SNAME()), -- SUSER_SNAME() стабильнее возвращает логин SQL-пользователя
        ClientID
    FROM inserted;
END;
GO

-- Триггер 5: Проверка корректности дат годности
CREATE OR ALTER TRIGGER trg_CheckGoodsDates ON Goods
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM inserted WHERE [Begin] >= [End])
        THROW 50005, 'Ошибка: Дата производства должна быть раньше даты годности!', 1;
END;
GO

-- Триггер 6: Запрет на удаление товара, который участвовал в продажах
CREATE OR ALTER TRIGGER trg_PreventDeleteSoldGoods ON Goods
INSTEAD OF DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM deleted d JOIN SaleDetail sd ON d.GoodsID = sd.GoodsID)
        THROW 50006, 'Ошибка: Нельзя удалить товар, который участвовал в продажах!', 1;
    
    DELETE FROM Goods WHERE GoodsID IN (SELECT GoodsID FROM deleted);
END;
GO

-- Триггер 7: Автоматический расчёт суммы счёт-фактуры (Оптимизирован)
CREATE OR ALTER TRIGGER trg_CalculateInvoiceSum ON SaleDetail
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    
    WITH AffectedBills AS (
        SELECT DISTINCT oi.CountNumber
        FROM OutInvoice oi
        WHERE oi.Invoice IN (SELECT Invoice FROM inserted UNION SELECT Invoice FROM deleted)
    ),
    NewSums AS (
        SELECT oi.CountNumber, SUM(sd.Quantity * g.Price) AS CalcSum
        FROM OutInvoice oi
        JOIN SaleDetail sd ON oi.Invoice = sd.Invoice
        JOIN Goods g ON sd.GoodsID = g.GoodsID
        WHERE oi.CountNumber IN (SELECT CountNumber FROM AffectedBills)
        GROUP BY oi.CountNumber
    )
    UPDATE ib
    SET ib.Sum = ISNULL(ns.CalcSum, 0)
    FROM InvoiceBill ib
    JOIN AffectedBills ab ON ib.CountNumber = ab.CountNumber
    LEFT JOIN NewSums ns ON ib.CountNumber = ns.CountNumber;
END;
GO

-- Триггер 8: Проверка, что поставщик действительно поставляет этот товар
CREATE OR ALTER TRIGGER trg_CheckSupplierGoods ON SupplyDetail
INSTEAD OF INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (
        SELECT 1 FROM inserted i
        JOIN SupplyInvoice si ON i.GoodsInvoice = si.GoodsInvoice
        LEFT JOIN SupplierGoods sg ON si.Seller = sg.Seller AND i.GoodsID = sg.GoodsID
        WHERE sg.Seller IS NULL
    ) THROW 50008, 'Ошибка: Поставщик не поставляет данный товар согласно справочнику!', 1;
    
    INSERT INTO SupplyDetail (GoodsInvoice, GoodsID, Quantity)
    SELECT GoodsInvoice, GoodsID, Quantity FROM inserted;
END;
GO

INSERT INTO Goods VALUES
(1, 'Аспирин', 'Acetylsalicylic acid', '2024-01-01', '2026-01-01', 1, 'RF-001-24', 'Bayer AG', 'Инструкция: принимать после еды. Дозировка: 500 мг.', 'Блистер 10шт', 50.00),
(2, 'Но-шпа', 'Drotaverine', '2024-02-01', '2026-02-01', 1, 'RF-002-24', 'Sanofi', 'Инструкция: спазмолитик. По 1-2 таблетки 3 раза в день.', 'Упаковка 20шт', 120.00),
(3, 'Градусник', NULL, '2024-03-01', '2028-03-01', 1, 'RF-003-24', 'Omron', 'Медицинский термометр, безртутный.', 'Коробка', 350.00),
(4, 'Бинт стерильный', NULL, '2024-04-01', '2029-04-01', 1, 'RF-004-24', 'Медпром', '5м х 10см, стерильный.', 'Рулон', 25.00),
(5, 'Цитрамон', 'Caffeine + Paracetamol', '2024-05-01', '2025-12-31', 1, 'RF-005-24', 'Фармстандарт', 'От головной боли.', 'Блистер 6шт', 30.00),
(6, 'Парацетамол', 'Paracetamol', '2024-06-01', '2026-06-01', 1, 'RF-006-24', 'Фармстандарт', 'Жаропонижающее. По 1 таблетке 3 раза в день.', 'Блистер 10шт', 40.00),
(7, 'Шприц 5мл', NULL, '2024-07-01', '2029-07-01', 1, 'RF-007-24', 'Медпром', 'Одноразовый шприц 5 мл.', 'Упаковка 100шт', 15.00),
(8, 'Корвалол', 'Menthol + Phenobarbital', '2024-08-01', '2026-08-01', 1, 'RF-008-24', 'Фармстандарт', 'Успокаивающее средство.', 'Флакон 25мл', 80.00),
(9, 'Активированный уголь', 'Charcoal', '2024-09-01', '2027-09-01', 1, 'RF-009-24', 'Медпром', 'При отравлениях. По 1 таблетке на 10 кг веса.', 'Блистер 10шт', 25.00),
(10, 'Йод', 'Iodine', '2024-10-01', '2026-10-01', 1, 'RF-010-24', 'Bayer AG', 'Антисептик для обработки ран.', 'Флакон 25мл', 45.00);

INSERT INTO Supplier VALUES
('ООО МедТех', 'Москва, ул. Ленина 15', '+7(495)123-45-67', '7701234567', 0),
('ЗАО ФармТрейд', 'СПб, Невский 88', '+7(812)234-56-78', '7802345678', 1),
('ИП Здоровье', 'Казань, Баумана 10', '+7(843)345-67-89', '7903456789', 0),
('ООО ФармСервис', 'Екатеринбург, ул. Малышева 20', '+7(343)456-78-90', '7709876543', 0),
('ЗАО МедКомплект', 'Новосибирск, Красный пр-т 50', '+7(383)567-89-01', '7801234567', 1);

INSERT INTO SupplyInvoice VALUES
(101, '2024-03-10', 'ООО МедТех'),
(102, '2024-03-15', 'ЗАО ФармТрейд'),
(103, '2024-03-20', 'ИП Здоровье'),
(104, '2024-04-05', 'ООО ФармСервис'),
(105, '2024-04-10', 'ЗАО МедКомплект');

INSERT INTO SupplyDetail VALUES
(101, 1, 1000), (101, 2, 500), (101, 6, 800),
(102, 3, 200), (102, 4, 1000), (102, 7, 500),
(103, 5, 800), (103, 8, 300),
(104, 9, 1000), (104, 10, 400),
(105, 1, 500), (105, 2, 300), (105, 3, 100);

INSERT INTO Client VALUES
(1, 'Городская больница №1', 'Москва, Пролетарский пр-т 5', '+7(495)999-88-77', '7709876543'),
(2, 'Аптека "Здоровье"', 'СПб, Невский 25', '+7(812)555-66-77', '7805556667'),
(3, 'Медицинский центр "Семья"', 'Казань, Чистопольская 12', '+7(843)222-33-44', '7902223344'),
(4, 'Областная больница', 'Екатеринбург, ул. Репина 8', '+7(343)111-22-33', '7701112233'),
(5, 'Аптека "Фарм+"', 'Новосибирск, Советская 45', '+7(383)444-55-66', '7804445566'),
(6, 'Детская поликлиника №3', 'Москва, ул. Детская 10', '+7(495)777-88-99', '7707778899');

INSERT INTO InvoiceBill VALUES
(2001, '2024-04-01', 25000.00, 0, 'Иванова', 1),
(2002, '2024-04-02', 12500.00, 1, 'Петров', 2),
(2003, '2024-04-03', 8000.00, 0, 'Иванова', 3),
(2004, '2024-04-05', 35000.00, 0, 'Сидорова', 4),
(2005, '2024-04-07', 15000.00, 1, 'Петров', 5),
(2006, '2024-04-10', 12000.00, 0, 'Иванова', 6),
(2007, '2024-04-12', 5000.00, 1, 'Сидорова', 2),
(2008, '2024-04-15', 28000.00, 0, 'Петров', 1);

INSERT INTO OutInvoice VALUES
(3001, 2001, 101), (3002, 2002, 102), (3003, 2003, 103),
(3004, 2004, 104), (3005, 2005, 105), (3006, 2006, 101),
(3007, 2007, 102), (3008, 2008, 104);

INSERT INTO SaleDetail VALUES
(3001, 1, 400), (3001, 2, 150), (3001, 6, 100),
(3002, 3, 30), (3002, 4, 200), (3002, 7, 100),
(3003, 5, 100), (3003, 8, 50),
(3004, 9, 200), (3004, 10, 80),
(3005, 1, 200), (3005, 2, 100), (3005, 3, 20),
(3006, 1, 150), (3006, 2, 80),
(3007, 4, 100), (3007, 7, 50),
(3008, 9, 150), (3008, 10, 60);

INSERT INTO SalesPerson VALUES
('Иванова', 'Мария', 'Старший менеджер'),
('Петров', 'Сергей', 'Продавец'),
('Сидорова', 'Елена', 'Кассир'),
('Кузнецов', 'Андрей', 'Продавец'),
('Смирнова', 'Ольга', 'Старший менеджер');

INSERT INTO SupplierGoods VALUES
('ООО МедТех', 1), ('ООО МедТех', 2), ('ООО МедТех', 6), ('ООО МедТех', 10),
('ЗАО ФармТрейд', 3), ('ЗАО ФармТрейд', 4), ('ЗАО ФармТрейд', 7),
('ИП Здоровье', 5), ('ИП Здоровье', 8),
('ООО ФармСервис', 9), ('ООО ФармСервис', 10), ('ООО ФармСервис', 2),
('ЗАО МедКомплект', 1), ('ЗАО МедКомплект', 3), ('ЗАО МедКомплект', 2);

COMMIT TRAN;
PRINT 'Все данные успешно загружены.';
GO


-- Триггер 1: Проверка регистрационного номера Минздрава
CREATE OR ALTER TRIGGER trg_CheckRF ON Goods
INSTEAD OF INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM inserted WHERE Yes = 1 AND (RF IS NULL OR TRIM(RF) = ''))
        THROW 50001, 'Ошибка: Лекарство, одобренное Минздравом, должно иметь регистрационный номер!', 1;
    
    INSERT INTO Goods (GoodsID, Name, International, [Begin], [End], Yes, RF, Producer, Instructions, Batch, Price)
    SELECT GoodsID, Name, International, [Begin], [End], Yes, RF, Producer, Instructions, Batch, Price FROM inserted;
END;
GO

INSERT INTO Goods (GoodsID, Name, International, [Begin], [End], Yes, RF, Producer, Instructions, Batch, Price)
VALUES (9999, 'Тестовое лекарство', 'TestDrug', '2024-01-01', '2028-01-01', 1, NULL, 'ТестПроизводитель', 'Инструкция', 'Блистер', 100.00);

-- Вставляем запись с NULL датой
INSERT INTO SupplyInvoice (GoodsInvoice, [Date], Seller) 
VALUES (9990, NULL, 'ООО МедТех');

PRINT 'Состояние ДО:';
SELECT * FROM SupplyInvoice WHERE GoodsInvoice = 9990;

PRINT '========================================';
PRINT 'ТЕСТ 2b: Автозаполнение даты поставки (множественная вставка)';
PRINT '========================================';

-- 1. ПОКАЗЫВАЕМ ДО
PRINT 'Состояние ДО:';
SELECT * FROM SupplyInvoice WHERE GoodsInvoice IN (9991, 9992, 9993);
-- Результат: (пусто)

-- 2. ВСТАВЛЯЕМ НЕСКОЛЬКО ЗАПИСЕЙ (смешанные даты: NULL, указанная дата, NULL)
PRINT 'Вставляем несколько поставок:';
PRINT '  - 9991: NULL дата';
PRINT '  - 9992: 2025-01-15 (указана)';
PRINT '  - 9993: NULL дата';
INSERT INTO SupplyInvoice (GoodsInvoice, [Date], Seller) VALUES
(9991, NULL, 'ООО МедТех'),
(9992, '2025-01-15', 'ЗАО ФармТрейд'),
(9993, NULL, 'ИП Здоровье');
PRINT '✓ Вставка выполнена (ошибки нет)';

-- 3. ПОКАЗЫВАЕМ ПОСЛЕ (NULL заменены на текущую дату, указанные сохранены)
PRINT 'Состояние ПОСЛЕ:';
PRINT '- 9991 (был NULL) → получил текущую дату';
PRINT '- 9992 (была 2025-01-15) → осталась 2025-01-15';
PRINT '- 9993 (был NULL) → получил текущую дату';
SELECT GoodsInvoice, [Date], Seller FROM SupplyInvoice WHERE GoodsInvoice IN (9991, 9992, 9993)
ORDER BY GoodsInvoice;

-- Ожидаемый результат:
-- | 9991 | 2026-05-24 | ООО МедТех     |
-- | 9992 | 2025-01-15 | ЗАО ФармТрейд  |
-- | 9993 | 2026-05-24 | ИП Здоровье    |

-- 4. ОЧИСТКА
DELETE FROM SupplyInvoice WHERE GoodsInvoice IN (9991, 9992, 9993);

PRINT 'ВЫВОД: Триггер автоматически заполнил NULL-даты, не тронув указанные';
PRINT '========================================';
GO

PRINT 'Состояние ДО:';
SELECT * FROM InvoiceBill WHERE CountNumber = 9988;
-- Результат: (пусто)

-- 2. ВСТАВЛЯЕМ С NULL
PRINT 'Вставляем счёт-фактуру:';
PRINT '  - DateStart = NULL';
PRINT '  - Worker = NULL';
INSERT INTO InvoiceBill (CountNumber, DateStart, Sum, Cash, Worker, ClientID)
VALUES (9988, NULL, 1000.00, 1, NULL, 1);
PRINT '✓ Вставка выполнена';

-- 3. ПОКАЗЫВАЕМ ПОСЛЕ
PRINT 'Состояние ПОСЛЕ:';
PRINT '- DateStart: NULL → ' + CAST(GETDATE() AS VARCHAR);
PRINT '- Worker: NULL → ' + SUSER_SNAME();
SELECT CountNumber, DateStart, Worker, Sum FROM InvoiceBill WHERE CountNumber = 9988;

-- 4. ОЧИСТКА
DELETE FROM OutInvoice WHERE CountNumber = 9988;
DELETE FROM InvoiceBill WHERE CountNumber = 9988;

PRINT 'Состояние ДО:';
SELECT * FROM Goods WHERE GoodsID = 9978;

PRINT 'Пытаемся вставить товар с Begin=2026-01-01, End=2025-01-01:';
PRINT '(Begin >= End) - это нарушение!';
BEGIN TRY
    INSERT INTO Goods (GoodsID, Name, Yes, [Begin], [End], Price)
    VALUES (9978, 'Ошибка дат', 0, '2026-01-01', '2025-01-01', 10.00);
    PRINT '✗ ОШИБКА: Вставка выполнена, хотя должна быть заблокирована!';
END TRY
BEGIN CATCH
    PRINT '✓ Ошибка: ' + ERROR_MESSAGE();
    -- Ожидаемый вывод: "Ошибка: Дата производства должна быть раньше даты годности!"
END CATCH

-- 3. СОСТОЯНИЕ ПОСЛЕ (товар НЕ добавился)
PRINT 'Состояние ПОСЛЕ:';
SELECT * FROM Goods WHERE GoodsID = 9978;
-- Результат: (пусто)

PRINT 'ВЫВОД: Триггер заблокировал вставку с некорректными датами';
PRINT '========================================';
GO

SELECT GoodsID, Name, Price FROM Goods WHERE GoodsID = 1;

SELECT GoodsID, Name, Price FROM Goods WHERE GoodsID = 1;

SELECT Invoice, GoodsID, Quantity FROM SaleDetail WHERE GoodsID = 1;

-- Сколько всего записей в таблице продаж?
SELECT COUNT(*) AS TotalSalesRecords FROM SaleDetail;

-- Какие товары реально продавались?
SELECT DISTINCT GoodsID FROM SaleDetail ORDER BY GoodsID;

-- Проверяем товары
SELECT GoodsID, Name, Price FROM Goods;

-- Проверяем выходных накладных
SELECT Invoice, CountNumber, GoodsInvoice FROM OutInvoice;

-- Проверяем счет-фактуры
SELECT CountNumber, ClientID FROM InvoiceBill;

-- Проверяем приходных накладных
SELECT GoodsInvoice, Seller FROM SupplyInvoice;

-- Просто вставляем данные
INSERT INTO SaleDetail (Invoice, GoodsID, Quantity)
VALUES
(3001, 1, 400),
(3001, 2, 150),
(3001, 6, 100),
(3002, 3, 30),
(3002, 4, 200),
(3002, 7, 100),
(3003, 5, 100),
(3003, 8, 50),
(3004, 9, 200),
(3004, 10, 80),
(3005, 1, 200),
(3005, 2, 100),
(3005, 3, 20);

PRINT 'Данные добавлены в SaleDetail';

-- Триггер 7: Автоматический расчёт суммы счёт-фактуры (Оптимизирован)
CREATE OR ALTER TRIGGER trg_CalculateInvoiceSum ON SaleDetail
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    
    WITH AffectedBills AS (
        SELECT DISTINCT oi.CountNumber
        FROM OutInvoice oi
        WHERE oi.Invoice IN (SELECT Invoice FROM inserted UNION SELECT Invoice FROM deleted)
    ),
    NewSums AS (
        SELECT oi.CountNumber, SUM(sd.Quantity * g.Price) AS CalcSum
        FROM OutInvoice oi
        JOIN SaleDetail sd ON oi.Invoice = sd.Invoice
        JOIN Goods g ON sd.GoodsID = g.GoodsID
        WHERE oi.CountNumber IN (SELECT CountNumber FROM AffectedBills)
        GROUP BY oi.CountNumber
    )
    UPDATE ib
    SET ib.Sum = ISNULL(ns.CalcSum, 0)
    FROM InvoiceBill ib
    JOIN AffectedBills ab ON ib.CountNumber = ab.CountNumber
    LEFT JOIN NewSums ns ON ib.CountNumber = ns.CountNumber;
END;
GO

-- ШАГ 1: Обновляем сроки годности, чтобы они не были просрочены на сегодня (май 2026)
UPDATE Goods SET [End] = '2027-01-01' WHERE GoodsID = 1;
UPDATE Goods SET [End] = '2027-02-01' WHERE GoodsID = 2;
UPDATE Goods SET [End] = '2026-12-31' WHERE GoodsID = 5;
PRINT '✓ Сроки годности обновлены. Триггер 3 больше не блокирует вставку.';

-- ШАГ 2: Вставляем данные о продажах
INSERT INTO SaleDetail (Invoice, GoodsID, Quantity)
VALUES
(3001, 1, 400), (3001, 2, 150), (3001, 6, 100),
(3002, 3, 30), (3002, 4, 200), (3002, 7, 100),
(3003, 5, 100), (3003, 8, 50),
(3004, 9, 200), (3004, 10, 80),
(3005, 1, 200), (3005, 2, 100), (3005, 3, 20);
PRINT '✓ Данные успешно добавлены в SaleDetail.';

-- ШАГ 3: Проверяем наличие продаж по Товару 1
SELECT Invoice, GoodsID, Quantity 
FROM SaleDetail 
WHERE GoodsID = 1;

-- ШАГ 4: ТЕСТИРУЕМ ТРИГГЕР 6 (Запрет удаления проданного товара)
PRINT '--- Начало теста Триггера 6 ---';
DELETE FROM Goods WHERE GoodsID = 1;