local QBCore = exports['qb-core']:GetCoreObject()
local Webhook = Config.WebhookURL

local function SanitizeText(value)
	if type(value) ~= "string" then
		return value
	end

	value = value:gsub("(?i)<%s*/%s*script%s*>", "")
	value = value:gsub("(?i)<%s*script.-%>", "")

	value = value:gsub("<", "&lt;")
	value = value:gsub(">", "&gt;")

	return value
end

local bought = {}
local pendingContracts = {}

local function NotifyPlayer(playerId, title, message, messageType)
	if not playerId or not message then return end

	if Config.NotificationSystem == 'okok' then
		TriggerClientEvent('okokNotify:Alert', playerId, title or '', message, Config.NotificationDuration or 10000, messageType or 'info')
	elseif Config.NotificationSystem == 'qbcore' then
		TriggerClientEvent('QBCore:Notify', playerId, message, messageType or 'primary', Config.NotificationDuration or 10000)
	end
end

local function LogExploit(sourceId, reason)
	if not Config.EnableExploitLogging then return end

	local src = tonumber(sourceId) or 0
	local xPlayer = QBCore.Functions.GetPlayer(src)
	local playerName = xPlayer and xPlayer.PlayerData and xPlayer.PlayerData.name or 'Unknown'
	local citizenid = xPlayer and xPlayer.PlayerData and xPlayer.PlayerData.citizenid or 'Unknown'

	TriggerEvent('qb-admin:server:banPlayer', src, reason or 'Contract exploit detected', 0)

	DropPlayer(src, '[NVRS Contract] Exploit tespit edildi: '..(reason or 'Bilinmiyor'))

	if Webhook ~= '' then
		local information = {
			{
				["color"] = 16711680,
				["author"] = {
					["icon_url"] = Config.IconURL,
					["name"] = 'NVRS Contract - Logs',
				},
				["title"] = 'Sözleşme Exploit Ban',
				["description"] = '**Player: **'..playerName..' (`'..src..'`)\n**CitizenID: **'..citizenid..'\n**Reason: **'..(reason or 'Bilinmiyor'),
				["footer"] = {
					["text"] = os.date(Config.DateFormat),
				}
			}
		}

		PerformHttpRequest(Webhook, function() end, 'POST', json.encode({username = 'NVRS Contract', embeds = information}), {['Content-Type'] = 'application/json'})
	end
end

local function ValidateTransferData(src, data)
	if type(data) ~= "table" then return false, "Invalid data table" end

	if tonumber(data.sourceIDSeller) ~= src then
		return false, "Source mismatch"
	end

	if type(data.targetIDSeller) ~= "number" or data.targetIDSeller <= 0 then
		return false, "Invalid target id"
	end

	if type(data.plateNumberSeller) ~= "string" or data.plateNumberSeller == "" then
		return false, "Invalid plate"
	end

	local price = tonumber(data.vehicle_price)
	if not price or price <= 0 then
		return false, "Invalid price"
	end

	return true
end

RegisterServerEvent('nvrsContract:changeVehicleOwner')
AddEventHandler('nvrsContract:changeVehicleOwner', function(data)
	local src = source
	local currentTime = os.time()

	if bought[src] and (currentTime - bought[src]) < (Config.TransferCooldown or 5) then
		return
	end

	bought[src] = currentTime

	local isValid, reason = ValidateTransferData(src, data)
	if not isValid then
		LogExploit(src, 'changeVehicleOwner - '..reason)
		return
	end

	local contract = pendingContracts[src]
	if not contract then
		LogExploit(src, 'changeVehicleOwner - no pending contract')
		return
	end

	if os.time() > contract.expires then
		NotifyPlayer(src, 'VEHICLE', 'The contract has expired.', 'error')
		NotifyPlayer(contract.targetID, 'VEHICLE', 'The contract has expired.', 'error')
		pendingContracts[src] = nil
		return
	end

	if contract.targetID ~= data.targetIDSeller or contract.plate ~= data.plateNumberSeller then
		LogExploit(src, 'changeVehicleOwner - contract mismatch')
		pendingContracts[src] = nil
		return
	end

	local _source = data.sourceIDSeller
	local target = data.targetIDSeller
	local plate = data.plateNumberSeller
	local model = data.modelSeller
	local source_name = data.sourceNameSeller
	local target_name = data.targetNameSeller
	local vehicle_price = tonumber(data.vehicle_price)

	local xPlayer = QBCore.Functions.GetPlayer(_source)
	local tPlayer = QBCore.Functions.GetPlayer(target)

	if not xPlayer or not tPlayer then
		pendingContracts[src] = nil
		return
	end

	TriggerClientEvent('vehiclekeys:client:SetOwner', _source, plate)
	TriggerClientEvent('vehiclekeys:client:SetOwner', target, plate)

	local webhookData = {
		model = model,
		plate = plate,
		target_name = target_name,
		source_name = source_name,
		vehicle_price = vehicle_price
	}

	exports['oxmysql']:execute('SELECT * FROM player_vehicles WHERE citizenid = @identifier AND plate = @plate', {
		['@identifier'] = xPlayer.PlayerData.citizenid,
		['@plate'] = plate
	}, function(result)
		if Config.RemoveMoneyOnSign then
			local bankMoney = tPlayer.PlayerData.money.bank

			if result[1] ~= nil then
				if bankMoney >= vehicle_price then
					exports['oxmysql']:execute('UPDATE player_vehicles SET citizenid = @target WHERE citizenid = @owner AND plate = @plate', {
						['@owner'] = xPlayer.PlayerData.citizenid,
						['@target'] = tPlayer.PlayerData.citizenid,
						['@plate'] = plate
					}, function(result2)
						if result2 ~= 0 then
							tPlayer.Functions.RemoveMoney('bank', vehicle_price)
							xPlayer.Functions.AddMoney('bank', vehicle_price)

							NotifyPlayer(_source, 'VEHICLE', 'You successfully sold the vehicle '..model..' with the plate number '..plate, 'success')
							NotifyPlayer(target, 'VEHICLE', 'You successfully bought the vehicle '..model..' with the plate number '..plate, 'success')

							if Webhook ~= '' then
								sellVehicleWebhook(webhookData)
							end
						end
					end)
				else
					NotifyPlayer(_source, 'VEHICLE', target_name.." doesn't have enough money to buy your vehicle", 'error')
					NotifyPlayer(target, 'VEHICLE', "You don't have enough money to buy "..source_name.."'s vehicle", 'error')
				end
			else
				NotifyPlayer(_source, 'VEHICLE', 'The vehicle with the plate number '..plate.." isn't yours", 'error')
				NotifyPlayer(target, 'VEHICLE', source_name.." tried to sell you a vehicle he doesn't owns", 'error')
			end
		else
			if result[1] ~= nil then
				exports['oxmysql']:execute('UPDATE player_vehicles SET citizenid = @target WHERE citizenid = @owner AND plate = @plate', {
					['@owner'] = xPlayer.PlayerData.citizenid,
					['@target'] = tPlayer.PlayerData.citizenid,
					['@plate'] = plate
				}, function(result2)
					if result2 ~= 0 then
						NotifyPlayer(_source, 'VEHICLE', 'You successfully sold the vehicle '..model..' with the plate number '..plate, 'success')
						NotifyPlayer(target, 'VEHICLE', 'You successfully bought the vehicle '..model..' with the plate number '..plate, 'success')

						if Webhook ~= '' then
							sellVehicleWebhook(webhookData)
						end
					end
				end)
			else
				NotifyPlayer(_source, 'VEHICLE', 'The vehicle with the plate number '..plate.." isn't yours", 'error')
				NotifyPlayer(target, 'VEHICLE', source_name.." tried to sell you a vehicle he doesn't owns", 'error')
			end
		end
	end)

	pendingContracts[src] = nil
end)

	QBCore.Functions.CreateCallback('nvrsContract:GetTargetName', function(source, cb, targetid)
	local target = QBCore.Functions.GetPlayer(targetid)
	local targetname = target.PlayerData.name

	cb(targetname)
end)

RegisterServerEvent('nvrsContract:SendVehicleInfo')
AddEventHandler('nvrsContract:SendVehicleInfo', function(description, price)
	local _source = source
	local xPlayer = QBCore.Functions.GetPlayer(_source)

	TriggerClientEvent('nvrsContract:GetVehicleInfo', _source, xPlayer.PlayerData.name, os.date(Config.DateFormat), description, price, _source)
end)

RegisterServerEvent('nvrsContract:SendContractToBuyer')
AddEventHandler('nvrsContract:SendContractToBuyer', function(data)
	local _source = source
	local xPlayer = QBCore.Functions.GetPlayer(_source)

	if not xPlayer then
		return
	end

	if tonumber(data.sourceID) ~= _source then
		LogExploit(_source, 'SendContractToBuyer - source mismatch')
		return
	end

	data.plateNumber   = SanitizeText(data.plateNumber)
	data.vehicleModel  = SanitizeText(data.vehicleModel)
	data.sourceName    = SanitizeText(data.sourceName)
	data.targetName    = SanitizeText(data.targetName)
	data.date          = SanitizeText(data.date)
	data.description   = SanitizeText(data.description)

	local targetId = tonumber(data.targetID)
	if not targetId or not QBCore.Functions.GetPlayer(targetId) then
		NotifyPlayer(_source, 'VEHICLE', 'Target player is not available.', 'error')
		return
	end

	pendingContracts[_source] = {
		targetID = targetId,
		plate = data.plateNumber,
		price = tonumber(data.price) or 0,
		expires = os.time() + (Config.ContractExpireSeconds or 300)
	}

	TriggerClientEvent("nvrsContract:OpenContractOnBuyer", data.targetID, data)
	TriggerClientEvent('nvrsContract:startContractAnimation', data.targetID)

	if Config.RemoveContractAfterUse then
		xPlayer.Functions.RemoveItem('contract', 1)
	end
end)

QBCore.Functions.CreateUseableItem('contract', function(source)
	local _source = source
	local xPlayer = QBCore.Functions.GetPlayer(_source)
	TriggerClientEvent('nvrsContract:OpenContractInfo', _source)
	TriggerClientEvent('nvrsContract:startContractAnimation', _source)
end)

function sellVehicleWebhook(data)
	local information = {
		{
			["color"] = 65352,
			["author"] = {
				["icon_url"] = Config.IconURL,
				["name"] = 'NVRS Contract - Logs',
			},
			["title"] = 'Araç Transfer Edildi',
			["description"] = '**Vehicle: **'..data.model..'**\nPlate: **'..data.plate..'**\nAraç Transfer Alan: **'..data.target_name..'**\nAraç Transfer Eden: **'..data.source_name..'**\nÜcret: **'..data.vehicle_price..'€',

			["footer"] = {
				["text"] = os.date(Config.DateFormat),
			}
		}
	}
	PerformHttpRequest(Webhook, function(err, text, headers) end, 'POST', json.encode({username = 'NVRS Contract', embeds = information}), {['Content-Type'] = 'application/json'})
end