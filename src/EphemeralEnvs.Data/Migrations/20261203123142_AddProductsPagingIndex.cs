using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace EphemeralEnvs.Data.Migrations
{
    /// <inheritdoc />
    public partial class AddProductsPagingIndex : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.CreateIndex(
                name: "ix_products_created_at_id",
                table: "products",
                columns: new[] { "created_at", "id" });
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropIndex(
                name: "ix_products_created_at_id",
                table: "products");
        }
    }
}
