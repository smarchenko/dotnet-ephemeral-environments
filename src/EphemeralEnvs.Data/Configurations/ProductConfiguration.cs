using EphemeralEnvs.Domain;

using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace EphemeralEnvs.Data.Configurations;

internal sealed class ProductConfiguration : IEntityTypeConfiguration<Product>
{
    public void Configure(EntityTypeBuilder<Product> builder)
    {
        builder.ToTable("products");

        builder.HasKey(p => p.Id);
        builder.Property(p => p.Id).HasColumnName("id").ValueGeneratedNever();
        // The column `title` is nullable until the release that makes it required: the previous version still inserts
        // rows without it. (The old column `name` is no longer mapped: nothing reads or writes it.)
        builder.Property(p => p.Title).HasColumnName("title").IsRequired(false).HasMaxLength(Product.TitleMaxLength);
        builder.Property(p => p.Price).HasColumnName("price").HasColumnType($"numeric({Product.PricePrecision},{Product.PriceScale})");
        builder.Property(p => p.CreatedAt).HasColumnName("created_at");

        // The order and the seek of GET /products (read backwards for newest first).
        builder.HasIndex(p => new { p.CreatedAt, p.Id }).HasDatabaseName("ix_products_created_at_id");
    }
}
