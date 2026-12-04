using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace EphemeralEnvs.Data.Migrations
{
    /// <inheritdoc />
    public partial class RenameProductNameToTitle : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.RenameColumn(
                name: "name",
                table: "products",
                newName: "title");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.RenameColumn(
                name: "title",
                table: "products",
                newName: "name");
        }
    }
}
