# ProductService - AmCart
FROM mcr.microsoft.com/dotnet/aspnet:8.0 AS base
# C8: the published base image lags behind Debian security updates (5 fixable HIGH CVEs found by
# the image gate, e.g. libpam CVE-2025-6020). Apply them at build time, like apk upgrade for the UI (C1).
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
EXPOSE 8080

FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build
WORKDIR /src

COPY ["Services/ProductService/ProductService.Api/ProductService.Api.csproj", "Services/ProductService/ProductService.Api/"]
COPY ["Services/ProductService/ProductService.Application/ProductService.Application.csproj", "Services/ProductService/ProductService.Application/"]
COPY ["Services/ProductService/ProductService.Domain/ProductService.Domain.csproj", "Services/ProductService/ProductService.Domain/"]
COPY ["Services/ProductService/ProductService.Infrastructure/ProductService.Infrastructure.csproj", "Services/ProductService/ProductService.Infrastructure/"]

RUN dotnet restore "Services/ProductService/ProductService.Api/ProductService.Api.csproj"
COPY . .
WORKDIR "/src/Services/ProductService/ProductService.Api"
RUN dotnet build "ProductService.Api.csproj" -c Release -o /app/build

FROM build AS publish
RUN dotnet publish "ProductService.Api.csproj" -c Release -o /app/publish /p:UseAppHost=false

FROM base AS final
WORKDIR /app
COPY --from=publish --chown=1654:1654 /app/publish .
USER app
ENTRYPOINT ["dotnet", "AmCart.ProductService.Api.dll"]
