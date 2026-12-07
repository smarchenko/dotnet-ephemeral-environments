using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace EphemeralEnvs.Data.Migrations
{
    /// <inheritdoc />
    public partial class MakeProductNameNullable : Migration
    {
        /// <summary>
        /// Stop writing the old column: it is no longer mapped, so new rows have no name. EF scaffolded a DropColumn
        /// here; that belongs to the release after this one (the contract step), so it is only made nullable.
        /// </summary>
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AlterColumn<string>(
                name: "name",
                table: "products",
                type: "character varying(200)",
                maxLength: 200,
                nullable: true,
                oldClrType: typeof(string),
                oldType: "character varying(200)",
                oldMaxLength: 200);
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            // Rows written since have no name: give them the title before the column becomes required again.
            migrationBuilder.Sql("UPDATE products SET name = title WHERE name IS NULL");

            migrationBuilder.AlterColumn<string>(
                name: "name",
                table: "products",
                type: "character varying(200)",
                maxLength: 200,
                nullable: false,
                oldClrType: typeof(string),
                oldType: "character varying(200)",
                oldMaxLength: 200,
                oldNullable: true);
        }
    }
}
